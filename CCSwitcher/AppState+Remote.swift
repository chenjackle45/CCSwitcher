import Foundation

private let log = FileLog("Remote")

/// The controlled side of remote control: answer status and switch requests
/// arriving over the unix socket. The client side is RemoteClient.
extension AppState {
    static let remoteControlEnabledKey = "remoteControlEnabled"

    /// Start or stop serving to match the setting. Safe to call repeatedly.
    func applyRemoteControlSetting() {
        let enabled = UserDefaults.standard.bool(forKey: Self.remoteControlEnabledKey)
        if !enabled {
            remoteControlServer?.stop()
            remoteControlServer = nil
            return
        }
        guard remoteControlServer?.isRunning != true else { return }

        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent((RemoteProtocol.socketPathFromHome as NSString).deletingLastPathComponent)
        let server = RemoteControlServer(directory: directory) { [weak self] request, server in
            guard let self else { return RemoteResponse.failure("unavailable").encodedLine() }
            return await self.answerRemoteRequest(request, via: server)
        }
        do {
            try server.start()
            remoteControlServer = server
            log.info("[remote] Listening")
        } catch {
            remoteControlServer = nil
            log.error("[remote] Could not start: \(error)")
        }
    }

    func answerRemoteRequest(_ data: Data, via server: RemoteControlServer) async -> Data {
        // A request still being read when remote control was turned off (or
        // off and on again) must not act: only the current server's count.
        guard remoteControlServer === server, server.isRunning else {
            return RemoteResponse.failure(RemoteProtocol.disabledError).encodedLine()
        }
        // The setting is shared with any other copy of the app (an installed
        // build beside a debug one); turning it off there reaches us only here.
        guard UserDefaults.standard.bool(forKey: Self.remoteControlEnabledKey) else {
            applyRemoteControlSetting()
            return RemoteResponse.failure(RemoteProtocol.disabledError).encodedLine()
        }
        let request: RemoteRequest
        switch RemoteRequest.parse(data) {
        case .success(let parsed): request = parsed
        case .failure(let error): return RemoteResponse.failure(error.rawValue).encodedLine()
        }

        switch request.op {
        case .status:
            return RemoteResponse(v: RemoteProtocol.version, status: remoteStatusSnapshot(),
                                  switchResult: nil, error: nil).encodedLine()
        case .switch:
            let result: SwitchResult
            if let account = accounts.first(where: { $0.id == request.accountId }) {
                log.info("[remote] Switch requested to \(account.id)")
                result = await switchTo(account)
            } else {
                result = .unknownAccount
            }
            log.info("[remote] Switch answered: \(result.rawValue)")
            return RemoteResponse(v: RemoteProtocol.version, status: nil, switchResult: result, error: nil).encodedLine()
        }
    }

    /// What this Mac's own cards show, with each account's own sample time so
    /// an old reading never passes for a fresh one.
    private func remoteStatusSnapshot() -> RemoteStatus {
        let obfuscated = !UserDefaults.standard.bool(forKey: "showFullEmail")
        return RemoteStatus(
            generatedAt: Date(),
            activeAccountId: activeAccount?.id,
            accounts: accounts.map { account in
                let error: RemoteAccountSnapshot.UsageError? = accountUsageErrors[account.id].map {
                    $0.isExpired ? .expired : ($0.isRateLimited ? .rateLimited : .other)
                }
                return RemoteAccountSnapshot(
                    id: account.id,
                    name: account.effectiveDisplayName(obfuscated: obfuscated),
                    bars: accountUsage[account.id]?.displayWindows,
                    sampledAt: accountUsageSampledAt[account.id],
                    error: error
                )
            }
        )
    }
}
