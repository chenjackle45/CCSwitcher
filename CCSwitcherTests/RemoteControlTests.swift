import XCTest

final class SwitchAdmissionTests: XCTestCase {
    /// A request for the current account while a switch to another one is in
    /// flight must hear "busy": the pending switch is about to make "already
    /// active" untrue.
    func testBusyWinsOverAlreadyActive() {
        XCTAssertEqual(SwitchAdmission.check(isSwitching: true, isLoggingIn: false, isAlreadyActive: true), .busy)
        XCTAssertEqual(SwitchAdmission.check(isSwitching: false, isLoggingIn: true, isAlreadyActive: true), .busy)
    }

    func testIdleOutcomes() {
        XCTAssertEqual(SwitchAdmission.check(isSwitching: false, isLoggingIn: false, isAlreadyActive: true), .alreadyActive)
        XCTAssertNil(SwitchAdmission.check(isSwitching: false, isLoggingIn: false, isAlreadyActive: false))
    }
}

final class RemoteProtocolTests: XCTestCase {
    private func parse(_ json: String) -> Result<RemoteRequest, RemoteRequest.ParseError> {
        RemoteRequest.parse(Data(json.utf8))
    }

    func testParsesStatusAndSwitch() throws {
        XCTAssertEqual(try parse(#"{"v":1,"op":"status"}"#).get(), .status())
        let id = UUID()
        XCTAssertEqual(try parse(#"{"v":1,"op":"switch","accountId":"\#(id.uuidString)"}"#).get(), .switchTo(id))
    }

    func testRejectsBadRequests() {
        XCTAssertEqual(parse(#"{"v":2,"op":"status"}"#), .failure(.unsupportedVersion))
        XCTAssertEqual(parse(#"{"v":2,"op":"teleport"}"#), .failure(.unsupportedVersion))
        XCTAssertEqual(parse(#"{"v":1,"op":"teleport"}"#), .failure(.malformed))
        XCTAssertEqual(parse(#"{"v":1,"op":"switch"}"#), .failure(.missingAccount))
        XCTAssertEqual(parse("not json"), .failure(.malformed))
        let huge = #"{"v":1,"op":"status","pad":""# + String(repeating: "x", count: 5000) + #""}"#
        XCTAssertEqual(parse(huge), .failure(.tooLarge))
    }

    func testRequestRoundTripsThroughTheWireFormat() throws {
        let request = RemoteRequest.switchTo(UUID())
        let data = try RemoteProtocol.encoder.encode(request)
        XCTAssertEqual(try RemoteRequest.parse(data).get(), request)
    }

    func testStatusCarriesNoCredentialOrEmailFields() throws {
        let status = RemoteStatus(generatedAt: Date(), activeAccountId: UUID(), accounts: [
            RemoteAccountSnapshot(id: UUID(), name: "u***@example.com", bars: nil, sampledAt: Date(), error: .expired),
        ])
        let reply = RemoteResponse(v: 1, status: status, switchResult: nil, error: nil)
        let text = String(decoding: reply.encodedLine(), as: UTF8.self).lowercased()
        for key in ["token", "secret", "oauth", "\"email\"", "refresh"] {
            XCTAssertFalse(text.contains(key), "reply mentions \(key)")
        }
        XCTAssertTrue(text.hasSuffix("\n"))
    }

    // MARK: Host alias

    func testHostAliasAcceptsPlainAliases() {
        for alias in ["prod", "my-mac.local", "host_2", "A1"] {
            XCTAssertTrue(RemoteHost.isValidAlias(alias), alias)
        }
    }

    func testHostAliasRejectsAnythingThatIsNotOneAlias() {
        for alias in ["", "-oProxyCommand=x", "user@host", "ssh://host", "host name", "host;rm", "$(x)", ".hidden", "主機"] {
            XCTAssertFalse(RemoteHost.isValidAlias(alias), alias)
        }
    }

    func testSSHArgumentsKeepTheAliasAsOneEntryAndTheCommandConstant() {
        let args = RemoteHost.sshArguments(alias: "prod")
        XCTAssertEqual(args.filter { $0 == "prod" }.count, 1)
        XCTAssertTrue(args.contains("BatchMode=yes"))
        XCTAssertEqual(args.last, #"/usr/bin/nc -U "$HOME/.ccswitcher/remote/ctl.sock""#)
    }

    // MARK: Reply interpretation

    private func line(_ reply: RemoteResponse) -> Data { reply.encodedLine() }

    /// The switch may already have run on the far side when ssh dies before
    /// the reply arrives; treating that as "could not connect" would be a lie.
    func testSwitchWithoutAReplyIsUnknownEvenWhenSSHFailed() {
        XCTAssertEqual(RemoteReply.interpretSwitch(exitCode: 255, stdout: Data()), .unknown)
        XCTAssertEqual(RemoteReply.interpretSwitch(exitCode: 1, stdout: Data()), .unknown)
        XCTAssertEqual(RemoteReply.interpretSwitch(exitCode: 0, stdout: Data("{\"v\":1".utf8)), .unknown)
    }

    /// A complete-looking reply is still not proof when ssh did not exit
    /// cleanly, the line is cut short, or it comes from another version.
    func testOnlyACleanSingleLineReplySettlesASwitch() {
        let ok = line(RemoteResponse(v: 1, status: nil, switchResult: .switched, error: nil))
        XCTAssertEqual(RemoteReply.interpretSwitch(exitCode: 255, stdout: ok), .unknown)
        XCTAssertEqual(RemoteReply.interpretSwitch(exitCode: 0, stdout: ok.dropLast()), .unknown)
        XCTAssertEqual(RemoteReply.interpretSwitch(exitCode: 0, stdout: ok + ok), .unknown)
        let otherVersion = line(RemoteResponse(v: 2, status: nil, switchResult: .switched, error: nil))
        XCTAssertEqual(RemoteReply.interpretSwitch(exitCode: 0, stdout: otherVersion), .unknown)
        XCTAssertEqual(RemoteReply.interpretSwitch(exitCode: 0, stdout: ok), .result(.switched))
    }

    /// Rows cross over exactly as the controlled Mac draws them — order
    /// included, which for legacy responses is fixed rather than sorted — and
    /// nothing about spend or credit limits rides along.
    func testBarsCrossOverInDisplayOrderAndNothingElse() throws {
        let raw = #"""
        {"five_hour":{"utilization":10,"resets_at":"2026-12-11T00:00:00Z"},
         "seven_day":{"utilization":50,"resets_at":"2026-12-14T00:00:00Z"},
         "seven_day_opus":{"utilization":20,"resets_at":"2026-12-14T00:00:00Z"},
         "seven_day_sonnet":{"utilization":80,"resets_at":"2026-12-15T00:00:00Z"},
         "extra_usage":{"is_enabled":true,"monthly_limit":5000,"used_credits":1234}}
        """#
        let usage = try JSONDecoder().decode(UsageAPIResponse.self, from: Data(raw.utf8))
        let snapshot = RemoteAccountSnapshot(id: UUID(), name: "a", bars: usage.displayWindows, sampledAt: nil, error: nil)
        let data = try RemoteProtocol.encoder.encode(snapshot)
        let text = String(decoding: data, as: UTF8.self)
        for key in ["extra_usage", "monthly_limit", "used_credits", "credits"] {
            XCTAssertFalse(text.contains(key), key)
        }
        let after = try XCTUnwrap(try RemoteProtocol.decoder.decode(RemoteAccountSnapshot.self, from: data).bars)
        let before = usage.displayWindows
        XCTAssertEqual(after.map(\.scopeName), [nil, nil, "Opus", "Sonnet"])
        XCTAssertEqual(after.map(\.scopeName), before.map(\.scopeName))
        XCTAssertEqual(after.map(\.isSession), before.map(\.isSession))
        XCTAssertEqual(after.map(\.utilization), before.map(\.utilization))
        XCTAssertEqual(after.map(\.resetsAt), before.map(\.resetsAt))
    }

    func testSwitchReplyIsTakenAtItsWord() {
        for result in [SwitchResult.switched, .busy, .alreadyActive, .failed, .switchedButShadowed, .unknownAccount] {
            let reply = RemoteResponse(v: 1, status: nil, switchResult: result, error: nil)
            XCTAssertEqual(RemoteReply.interpretSwitch(exitCode: 0, stdout: line(reply)), .result(result))
        }
    }

    func testStatusOutcomes() {
        guard case .unreachable = RemoteReply.interpretStatus(exitCode: 255, stdout: Data()) else { return XCTFail() }
        guard case .endpointUnavailable = RemoteReply.interpretStatus(exitCode: 1, stdout: Data()) else { return XCTFail() }
        guard case .failed = RemoteReply.interpretStatus(exitCode: 0, stdout: Data("junk".utf8)) else { return XCTFail() }
        guard case .incompatibleVersion = RemoteReply.interpretStatus(exitCode: 0, stdout: line(.failure("unsupportedVersion"))) else { return XCTFail() }
        guard case .endpointUnavailable = RemoteReply.interpretStatus(exitCode: 0, stdout: line(.failure(RemoteProtocol.disabledError))) else { return XCTFail() }
        let newer = Data(#"{"v":2}"#.utf8 + [0x0A])
        guard case .incompatibleVersion = RemoteReply.interpretStatus(exitCode: 0, stdout: newer) else { return XCTFail() }

        let id = UUID()
        let status = RemoteStatus(generatedAt: Date(timeIntervalSince1970: 1_800_000_000), activeAccountId: id, accounts: [])
        guard case .status(let decoded) = RemoteReply.interpretStatus(
            exitCode: 0, stdout: line(RemoteResponse(v: 1, status: status, switchResult: nil, error: nil))
        ) else { return XCTFail() }
        XCTAssertEqual(decoded.activeAccountId, id)
        XCTAssertEqual(decoded.generatedAt, status.generatedAt)
    }
}

final class RemoteControlServerTests: XCTestCase {
    private var directory: URL!
    private var servers: [RemoteControlServer] = []

    override func setUp() {
        // Short on purpose: unix socket paths are capped at 104 bytes.
        directory = URL(fileURLWithPath: "/tmp/ccs-\(UUID().uuidString.prefix(8))/remote")
    }

    override func tearDown() {
        servers.forEach { $0.stop() }
        try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
    }

    private func makeServer(_ handler: @escaping RemoteControlServer.Handler = { _, _ in Data("pong\n".utf8) }) -> RemoteControlServer {
        let server = RemoteControlServer(directory: directory, handler: handler)
        servers.append(server)
        return server
    }

    /// Connects, optionally sends, then reads until the server closes.
    private func exchange(_ path: String, send: Data?) -> Data? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let ok = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        guard ok else { return nil }
        if let send { _ = send.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) } }
        var tv = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            out.append(buffer, count: n)
        }
        return out
    }

    func testOneRequestOneReplyAndPrivatePermissions() throws {
        let server = makeServer { request, _ in request + Data("!\n".utf8) }
        try server.start()
        XCTAssertEqual(exchange(server.socketPath, send: Data("hello\n".utf8)), Data("hello!\n".utf8))

        let dirMode = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        XCTAssertEqual(dirMode, 0o700)
        let sockMode = try FileManager.default.attributesOfItem(atPath: server.socketPath)[.posixPermissions] as? Int
        XCTAssertEqual(sockMode, 0o600)
    }

    func testARequestAtTheCapIsReadAndOnePastItIsNot() throws {
        let server = makeServer { request, _ in Data("\(request.count)\n".utf8) }
        try server.start()
        let atCap = Data(repeating: 0x61, count: RemoteProtocol.maxRequestBytes) + Data([0x0A])
        XCTAssertEqual(exchange(server.socketPath, send: atCap), Data("\(RemoteProtocol.maxRequestBytes)\n".utf8))
        let pastCap = Data(repeating: 0x61, count: RemoteProtocol.maxRequestBytes + 1) + Data([0x0A])
        let reply = exchange(server.socketPath, send: pastCap).map { String(decoding: $0, as: UTF8.self) } ?? ""
        XCTAssertTrue(reply.contains("badRequest"), reply)
    }

    func testAStoppedServerCanStartAgainOnTheSamePath() throws {
        let first = makeServer()
        try first.start()
        first.stop()
        let second = makeServer()
        try second.start()
        XCTAssertEqual(exchange(second.socketPath, send: Data("x\n".utf8)), Data("pong\n".utf8))
    }

    func testSomethingThatIsNotASocketIsLeftAlone() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("ctl.sock").path
        FileManager.default.createFile(atPath: path, contents: Data("keep".utf8))
        XCTAssertThrowsError(try makeServer().start())
        XCTAssertEqual(FileManager.default.contents(atPath: path), Data("keep".utf8))
    }

    /// A client that sends half a line and stalls must not hold up the next one.
    func testAStalledClientDoesNotBlockTheNext() throws {
        let server = makeServer()
        try server.start()

        let stalled = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(stalled) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(server.socketPath.utf8)) }
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(stalled, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        _ = Darwin.write(stalled, "{\"v\":", 5)

        let started = Date()
        XCTAssertEqual(exchange(server.socketPath, send: Data("x\n".utf8)), Data("pong\n".utf8))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testAClientThatHangsUpEarlyLeavesTheServerServing() throws {
        let server = makeServer { _, _ in
            try? await Task.sleep(nanoseconds: 200_000_000)
            return Data("late\n".utf8)
        }
        try server.start()
        _ = exchangeAndHangUp(server.socketPath)
        try? await_(0.5)
        XCTAssertEqual(exchange(server.socketPath, send: Data("x\n".utf8)), Data("late\n".utf8))
    }

    private func exchangeAndHangUp(_ path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let ok = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        _ = Darwin.write(fd, "x\n", 2)
        close(fd)
        return ok
    }

    private func await_(_ seconds: TimeInterval) throws {
        let done = expectation(description: "wait")
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { done.fulfill() }
        wait(for: [done], timeout: seconds + 2)
    }

    func testALiveEndpointIsNotTakenOver() throws {
        let first = makeServer()
        try first.start()
        let second = makeServer()
        XCTAssertThrowsError(try second.start()) { XCTAssertEqual($0 as? RemoteControlServer.StartError, .inUse) }
        XCTAssertEqual(exchange(first.socketPath, send: Data("x\n".utf8)), Data("pong\n".utf8))
    }

    func testALeftoverSocketFileIsReplaced() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // A bound-then-abandoned socket: the file exists, nobody listens.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = directory.appendingPathComponent("ctl.sock").path
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        close(fd)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))

        let server = makeServer()
        try server.start()
        XCTAssertEqual(exchange(server.socketPath, send: Data("x\n".utf8)), Data("pong\n".utf8))
    }

    func testStopRemovesTheEndpoint() throws {
        let server = makeServer()
        try server.start()
        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: server.socketPath))
        XCTAssertNil(exchange(server.socketPath, send: Data("x\n".utf8)))
    }

    func testAPathPastTheSocketLimitIsRefused() {
        let long = URL(fileURLWithPath: "/tmp/" + String(repeating: "d", count: 120))
        let server = RemoteControlServer(directory: long, handler: { _, _ in Data() })
        XCTAssertThrowsError(try server.start()) { XCTAssertEqual($0 as? RemoteControlServer.StartError, .pathTooLong) }
    }
}
