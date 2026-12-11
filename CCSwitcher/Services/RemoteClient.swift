import Foundation

/// The controlling side of remote control: one `ssh <alias> nc -U …` per
/// request. How replies are read lives in RemoteReply, where it is tested.
enum RemoteClient {
    static let hostAliasKey = "remoteHostAlias"

    static func fetchStatus(alias: String) async -> RemoteStatusOutcome {
        let (code, out) = await run(.status(), alias: alias, timeout: 20)
        return RemoteReply.interpretStatus(exitCode: code, stdout: out)
    }

    static func fetchUsage(alias: String) async -> RemoteUsageOutcome {
        let (code, out) = await run(.usage(), alias: alias, timeout: 20)
        return RemoteReply.interpretUsage(exitCode: code, stdout: out)
    }

    /// Generous on purpose: the far side answers after its post-switch refresh.
    static func switchAccount(_ id: UUID, alias: String) async -> RemoteSwitchOutcome {
        let (code, out) = await run(.switchTo(id), alias: alias, timeout: 90)
        return RemoteReply.interpretSwitch(exitCode: code, stdout: out)
    }

    /// ssh's exit code and stdout. Past `timeout` the caller gets -1 at once —
    /// which every interpreter reads as "no answer" — and ssh is terminated
    /// behind it, rather than the caller waiting on ssh to agree to exit.
    private static func run(_ request: RemoteRequest, alias: String, timeout: TimeInterval) async -> (Int32, Data) {
        guard RemoteHost.isValidAlias(alias), let encoded = try? RemoteProtocol.encoder.encode(request) else {
            return (-1, Data())
        }
        let payload = encoded + Data([0x0A])

        return await withCheckedContinuation { continuation in
            let once = Once()
            let answer: @Sendable ((Int32, Data)) -> Void = { result in
                if once.claim() { continuation.resume(returning: result) }
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                process.arguments = RemoteHost.sshArguments(alias: alias)
                let input = Pipe(), output = Pipe()
                process.standardInput = input
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    answer((-1, Data()))
                    return
                }
                let timedOut = DispatchWorkItem {
                    answer((-1, Data()))
                    if process.isRunning { process.terminate() }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timedOut)

                // ssh may already be gone (bad host, refused key). FileHandle's
                // write would raise an uncatchable exception and the default
                // SIGPIPE would kill the app, so write raw and ignore the signal.
                signal(SIGPIPE, SIG_IGN)
                let fd = input.fileHandleForWriting.fileDescriptor
                _ = payload.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
                try? input.fileHandleForWriting.close()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                timedOut.cancel()
                let code = process.terminationReason == .uncaughtSignal ? -1 : process.terminationStatus
                answer((code, data))
            }
        }
    }
}

/// True for the first caller only: the timeout and ssh's own exit race to
/// answer, and a continuation may be resumed exactly once.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
