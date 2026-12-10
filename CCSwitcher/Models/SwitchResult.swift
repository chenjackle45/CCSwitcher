import Foundation

/// What a switch request came to. Remote control reports it back over SSH, so
/// the cases are stable codes rather than messages (which can carry an email).
enum SwitchResult: String, Codable, Sendable {
    case switched
    /// Switched, but the Claude CLI authenticates some other way, so it will
    /// not actually use the account.
    case switchedButShadowed
    case alreadyActive
    case busy
    case unknownAccount
    case failed
}

enum SwitchAdmission {
    /// Whether a switch may start, decided in one step with no suspension in
    /// between. Busy is checked first: while a switch is in flight the active
    /// account is about to change, so "already active" would be a promise the
    /// pending switch then breaks.
    static func check(isSwitching: Bool, isLoggingIn: Bool, isAlreadyActive: Bool) -> SwitchResult? {
        if isSwitching || isLoggingIn { return .busy }
        if isAlreadyActive { return .alreadyActive }
        return nil
    }
}
