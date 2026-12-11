import Foundation

/// Remote control: another Mac reads this Mac's usage and switches its active
/// account by running `ssh <alias> nc -U <socket>` — one JSON line in, one out.
/// The switch itself always runs in the desktop app here, so credentials never
/// leave this machine and nothing about them is ever sent.
enum RemoteProtocol {
    static let version = 1
    static let maxRequestBytes = 4096
    /// Relative to the home directory on the controlled Mac.
    static let socketPathFromHome = ".ccswitcher/remote/ctl.sock"
    /// Sent when remote control was turned off after the request came in.
    static let disabledError = "disabled"
    /// Sent for `usage` before this Mac has a complete day's figures (just
    /// launched, or its last scan straddled midnight): an empty summary here
    /// would read as a real $0.
    static let notReadyError = "notReady"
    /// How many calendar days of cost history a `usage` reply carries.
    static let usageHistoryDays = 30

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

struct RemoteRequest: Codable, Equatable, Sendable {
    enum Op: String, Codable, Sendable { case status, `switch`, usage }

    let v: Int
    let op: Op
    let accountId: UUID?

    static func status() -> RemoteRequest { RemoteRequest(v: RemoteProtocol.version, op: .status, accountId: nil) }
    static func switchTo(_ id: UUID) -> RemoteRequest { RemoteRequest(v: RemoteProtocol.version, op: .switch, accountId: id) }
    static func usage() -> RemoteRequest { RemoteRequest(v: RemoteProtocol.version, op: .usage, accountId: nil) }

    enum ParseError: String, Error { case tooLarge, malformed, unsupportedVersion, missingAccount }

    static func parse(_ data: Data) -> Result<RemoteRequest, ParseError> {
        guard data.count <= RemoteProtocol.maxRequestBytes else { return .failure(.tooLarge) }
        // Version first, on its own: a newer client may send an op this build
        // has never heard of, and that should read as "too new", not "garbage".
        struct Versioned: Decodable { let v: Int }
        guard let versioned = try? RemoteProtocol.decoder.decode(Versioned.self, from: data) else {
            return .failure(.malformed)
        }
        guard versioned.v == RemoteProtocol.version else { return .failure(.unsupportedVersion) }
        guard let request = try? RemoteProtocol.decoder.decode(RemoteRequest.self, from: data) else {
            return .failure(.malformed)
        }
        if request.op == .switch && request.accountId == nil { return .failure(.missingAccount) }
        return .success(request)
    }
}

struct RemoteAccountSnapshot: Codable, Sendable {
    enum UsageError: String, Codable, Sendable { case expired, rateLimited, other }

    let id: UUID
    /// What the controlled Mac's own card shows, masked per its own setting.
    let name: String
    /// The rows this Mac's own card draws, in its order: title parts, percent
    /// and reset time only — nothing about spend or credit limits.
    let bars: [UsageDisplayWindow]?
    let sampledAt: Date?
    let error: UsageError?
    /// Whether a full account still runs on extra usage. Optional so a host on
    /// an older build, which omits it, still decodes (read as "not known").
    var extraUsageOn: Bool? = nil
}

struct RemoteStatus: Codable, Sendable {
    let generatedAt: Date
    let activeAccountId: UUID?
    let accounts: [RemoteAccountSnapshot]
}

/// One day of this Mac's own Claude Code spend, as its Cost tab shows it.
struct RemoteDailyCost: Codable, Sendable, Equatable {
    let date: String // "yyyy-MM-dd" in the sender's time zone
    let totalCost: Double
    let modelBreakdown: [String: Double]
    let sessionCount: Int
    let totalTokens: Int
}

/// Today's activity counters on the sending Mac.
struct RemoteActivity: Codable, Sendable, Equatable {
    let conversationTurns: Int
    let activeCodingMinutes: Int
    let linesWritten: Int
    let modelUsage: [String: Int]
}

/// The answer to `usage`: spend and activity this Mac computed from its own
/// session logs. Aggregates only — no conversation, file or account content.
struct RemoteUsageSummary: Codable, Sendable, Equatable {
    /// The time zone the day keys were computed in, recorded with the scan.
    let timeZoneId: String
    /// The one day every figure here was computed for. Activity has no date of
    /// its own, so it only counts toward a matching local day.
    let statsDay: String
    let activity: RemoteActivity
    /// Days with spend in the last `usageHistoryDays` calendar days up to
    /// `statsDay`; a day missing here had no recorded spend on that Mac.
    let daily: [RemoteDailyCost]
}

struct RemoteResponse: Codable, Sendable {
    let v: Int
    let status: RemoteStatus?
    let switchResult: SwitchResult?
    let error: String?
    /// Only in replies to `usage`; older builds neither send nor expect it.
    var usage: RemoteUsageSummary? = nil

    static func failure(_ code: String) -> RemoteResponse {
        RemoteResponse(v: RemoteProtocol.version, status: nil, switchResult: nil, error: code)
    }

    func encodedLine() -> Data {
        var data = (try? RemoteProtocol.encoder.encode(self)) ?? Data(#"{"v":1,"error":"encoding"}"#.utf8)
        data.append(0x0A)
        return data
    }
}

// MARK: - Client side

enum RemoteHost {
    /// One `Host` alias from ~/.ssh/config, nothing else: it reaches ssh as its
    /// own argv entry, and a leading "-" would be read as an option, "@" or ":"
    /// would bypass the config, and anything else has no business in an alias.
    static func isValidAlias(_ alias: String) -> Bool {
        guard let first = alias.unicodeScalars.first, alias.count <= 253 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let alphanumeric = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return alphanumeric.contains(first) && alias.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// `$HOME` is expanded by the remote shell, so the path does not depend on
    /// where sshd starts the command.
    static func sshArguments(alias: String) -> [String] {
        ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", alias,
         "/usr/bin/nc -U \"$HOME/\(RemoteProtocol.socketPathFromHome)\""]
    }
}

enum RemoteStatusOutcome {
    case status(RemoteStatus)
    /// ssh itself failed (exit 255): host down, auth refused, alias unknown.
    case unreachable
    /// Reached the Mac but nothing listens: remote control is off there, or
    /// that app is too old or not running.
    case endpointUnavailable
    case incompatibleVersion
    case failed
}

enum RemoteUsageOutcome: Equatable {
    case summary(RemoteUsageSummary)
    /// That Mac has not finished its first scan of the day yet.
    case notReady
    /// A complete v1 reply saying it could not read the request: an older
    /// build that has no `usage` op.
    case unsupported
    case unreachable
    case endpointUnavailable
    case incompatibleVersion
    case failed
}

enum RemoteSwitchOutcome: Equatable {
    case result(SwitchResult)
    /// The request may have arrived and run; only a fresh status can tell.
    case unknown
}

enum RemoteReply {
    /// The reply, only if exactly one newline-terminated line arrived.
    private static func response(from stdout: Data) -> RemoteResponse? {
        guard stdout.last == 0x0A, stdout.firstIndex(of: 0x0A) == stdout.count - 1 else { return nil }
        return try? RemoteProtocol.decoder.decode(RemoteResponse.self, from: stdout.dropLast())
    }

    static func interpretStatus(exitCode: Int32, stdout: Data) -> RemoteStatusOutcome {
        if let reply = response(from: stdout) {
            guard reply.v == RemoteProtocol.version else { return .incompatibleVersion }
            if reply.error == RemoteRequest.ParseError.unsupportedVersion.rawValue { return .incompatibleVersion }
            if reply.error == RemoteProtocol.disabledError { return .endpointUnavailable }
            if let status = reply.status { return .status(status) }
            return .failed
        }
        switch exitCode {
        case 255: return .unreachable
        case 1 where stdout.isEmpty: return .endpointUnavailable
        default: return .failed
        }
    }

    /// A `malformed` answer to a well-formed `usage` request can only mean the
    /// far side does not know the op; everything else keeps its own reason.
    static func interpretUsage(exitCode: Int32, stdout: Data) -> RemoteUsageOutcome {
        if let reply = response(from: stdout) {
            guard reply.v == RemoteProtocol.version else { return .incompatibleVersion }
            if let usage = reply.usage { return .summary(usage) }
            switch reply.error {
            case RemoteRequest.ParseError.unsupportedVersion.rawValue: return .incompatibleVersion
            case RemoteRequest.ParseError.malformed.rawValue: return .unsupported
            case RemoteProtocol.disabledError: return .endpointUnavailable
            case RemoteProtocol.notReadyError: return .notReady
            default: return .failed
            }
        }
        switch exitCode {
        case 255: return .unreachable
        case 1 where stdout.isEmpty: return .endpointUnavailable
        default: return .failed
        }
    }

    /// Only a complete reply settles a switch. Any other ending — ssh dying
    /// after the request went out included — is unknown, never "not done".
    static func interpretSwitch(exitCode: Int32, stdout: Data) -> RemoteSwitchOutcome {
        guard exitCode == 0, let reply = response(from: stdout), reply.v == RemoteProtocol.version,
              let result = reply.switchResult else { return .unknown }
        return .result(result)
    }
}
