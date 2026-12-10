import Foundation

/// Listens on a unix socket for remote-control requests: one line in, one line
/// out, then the connection closes. Who may connect is decided by the file
/// system — the directory is the user's own and mode 0700 — which is the same
/// boundary ssh login as this user already gives.
final class RemoteControlServer: @unchecked Sendable {
    /// Gets the request line and the server that accepted it, so the owner can
    /// refuse requests that outlived the server (remote control switched off,
    /// or off and on again, while the request was still being read).
    typealias Handler = @Sendable (Data, RemoteControlServer) async -> Data

    enum StartError: Error, Equatable {
        case pathTooLong
        /// Another live instance (say an installed build next to a debug one)
        /// owns this endpoint; it is left alone.
        case inUse
        case system(String)
    }

    static let readDeadline: TimeInterval = 5

    let socketPath: String
    private let lockPath: String
    private let handler: Handler
    private let lock = NSLock()
    /// Held from start to stop: the one instance allowed to touch the socket
    /// path. The kernel drops it if the process dies, so a crash never strands it.
    private var lockFD: Int32 = -1
    private var stopped = true

    init(directory: URL, handler: @escaping Handler) {
        self.socketPath = directory.appendingPathComponent("ctl.sock").path
        self.lockPath = directory.appendingPathComponent("ctl.lock").path
        self.handler = handler
    }

    func start() throws {
        lock.lock(); defer { lock.unlock() }
        guard stopped else { return }
        // A client that hangs up before its reply would otherwise kill the
        // app with SIGPIPE on write; SO_NOSIGPIPE alone did not stop it on
        // unix sockets. Failed writes are handled by their return value.
        signal(SIGPIPE, SIG_IGN)

        var address = sockaddr_un()
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw StartError.pathTooLong }

        let directory = (socketPath as NSString).deletingLastPathComponent
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            // Tighten an existing directory too; only this one level is touched.
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
        } catch {
            throw StartError.system("directory: \(error.localizedDescription)")
        }

        let lockFD = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lockFD >= 0 else { throw StartError.system("lock: \(errno)") }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            close(lockFD)
            throw StartError.inUse
        }

        func fail(_ error: StartError, closing fd: Int32 = -1, unlinking: Bool = false) -> StartError {
            if fd >= 0 { close(fd) }
            if unlinking { unlink(socketPath) }
            close(lockFD)
            return error
        }

        // Holding the lock, whatever sits at the path was left by an instance
        // that is gone. Only a socket is cleared; anything else is not ours.
        if let type = try? FileManager.default.attributesOfItem(atPath: socketPath)[.type] as? FileAttributeType {
            guard type == .typeSocket else { throw fail(.system("not a socket: \(socketPath)")) }
            unlink(socketPath)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw fail(.system("socket: \(errno)")) }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { throw fail(.system("bind: \(errno)"), closing: fd) }
        guard chmod(socketPath, 0o600) == 0 else { throw fail(.system("chmod: \(errno)"), closing: fd, unlinking: true) }
        guard listen(fd, 8) == 0 else { throw fail(.system("listen: \(errno)"), closing: fd, unlinking: true) }

        self.lockFD = lockFD
        stopped = false

        // Strong on purpose: the loop owns the only close of `fd`, so it must
        // run even if the server is stopped and released before it starts.
        let thread = Thread { self.acceptLoop(fd) }
        thread.name = "RemoteControlServer.accept"
        thread.start()
    }

    /// Stops accepting and gives the endpoint up. The accept loop notices
    /// within half a second and closes the listening socket itself, so its
    /// descriptor can never be reused under it.
    func stop() {
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { return }
        stopped = true
        unlink(socketPath)
        close(lockFD)
        lockFD = -1
    }

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return !stopped
    }

    // MARK: - Connections

    private func acceptLoop(_ fd: Int32) {
        defer { close(fd) }
        while isRunning {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, 500)
            guard ready > 0, isRunning else { continue }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { continue }
            // The read deadline counts from here, not from when a worker
            // thread gets round to it.
            let deadline = Date().addingTimeInterval(Self.readDeadline)
            // Each connection on its own, so a half-sent request never holds up
            // the next one — a second switch must be able to hear "busy".
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                serve(client, deadline: deadline)
            }
        }
    }

    private func serve(_ fd: Int32, deadline: Date) {
        guard let request = Self.readLine(fd, deadline: deadline) else {
            Self.write(fd, RemoteResponse.failure("badRequest").encodedLine())
            close(fd)
            return
        }
        Task {
            let reply = await handler(request, self)
            Self.write(fd, reply)
            close(fd)
        }
    }

    /// The bytes before the first newline, if they arrive within the cap and
    /// the deadline. nil when either runs out or the peer hangs up first.
    private static func readLine(_ fd: Int32, deadline: Date) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            if let newline = data.firstIndex(of: 0x0A) {
                let line = data.prefix(upTo: newline)
                return line.count <= RemoteProtocol.maxRequestBytes ? line : nil
            }
            guard data.count <= RemoteProtocol.maxRequestBytes else { return nil }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, Int32(remaining * 1000))
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { return nil }
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else { return nil }
            data.append(buffer, count: count)
        }
    }

    private static func write(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let sent = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if sent < 0 && errno == EINTR { continue }
                guard sent > 0 else { return }  // peer gone; nothing more to do
                offset += sent
            }
        }
    }
}
