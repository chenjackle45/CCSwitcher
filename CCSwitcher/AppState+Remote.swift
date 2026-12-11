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
        case .usage:
            guard let summary = remoteUsageSummary() else {
                return RemoteResponse.failure(RemoteProtocol.notReadyError).encodedLine()
            }
            return RemoteResponse(v: RemoteProtocol.version, status: nil, switchResult: nil, error: nil,
                                  usage: summary).encodedLine()
        }
    }

    /// This Mac's own spend and activity, as its own tabs show them, for the
    /// last `usageHistoryDays` days. nil until a scan has fixed one day for
    /// every figure: an empty summary would read as a real $0.
    func remoteUsageSummary() -> RemoteUsageSummary? {
        guard let day = statsDay else { return nil }
        let start = CombinedCost.dayString(byAdding: -(RemoteProtocol.usageHistoryDays - 1), to: day) ?? day
        let daily = costSummary.dailyCosts
            .filter { $0.date >= start && $0.date <= day }
            .map { RemoteDailyCost(date: $0.date, totalCost: $0.totalCost, modelBreakdown: $0.modelBreakdown,
                                   sessionCount: $0.sessionCount, totalTokens: $0.totalTokens) }
        let activity = RemoteActivity(conversationTurns: activityStats.conversationTurns,
                                      activeCodingMinutes: activityStats.activeCodingMinutes,
                                      linesWritten: activityStats.linesWritten,
                                      modelUsage: activityStats.modelUsage)
        return RemoteUsageSummary(timeZoneId: statsTimeZoneId, statsDay: day, activity: activity, daily: daily)
    }

    // MARK: - Asking the remote Mac

    static let remoteUsageInterval: TimeInterval = 120

    /// Ask the remote Mac for its spend, at most once per interval per host
    /// and never while this cycle waits: the reply lands whenever it comes.
    func refreshRemoteUsageIfDue(now: Date = Date()) {
        let alias = UserDefaults.standard.string(forKey: RemoteClient.hostAliasKey) ?? ""
        // Another host (or none) since the last reply: its figures must go now.
        if remoteUsage?.alias != alias { remoteUsage = nil }
        guard RemoteHost.isValidAlias(alias) else {
            remoteUsageAttempt = nil
            return
        }
        if let attempt = remoteUsageAttempt, attempt.alias == alias,
           now.timeIntervalSince(attempt.at) < Self.remoteUsageInterval {
            return
        }
        remoteUsageAttempt = (alias, now)
        remoteUsageGeneration += 1
        let generation = remoteUsageGeneration
        Task { [weak self] in
            let outcome = await RemoteClient.fetchUsage(alias: alias)
            guard let self, generation == self.remoteUsageGeneration,
                  UserDefaults.standard.string(forKey: RemoteClient.hostAliasKey) == alias else { return }
            self.remoteUsage = RemoteUsageFetch(alias: alias, outcome: outcome)
            if case .summary = outcome {} else {
                log.info("[remote] usage from host unavailable: \(String(describing: outcome).prefix(40))")
            }
        }
    }

    /// Today on both Macs, as both "today" cards show it.
    var combinedToday: CombinedToday {
        CombinedCost.today(local: costSummary.dailyCosts, contribution: remoteContribution,
                           localToday: CombinedCost.dayString(Date()))
    }

    /// Why today's figures here do not include the remote Mac, or nil when
    /// they do (or no remote Mac is configured).
    var remoteUsageNote: String? {
        let alias = UserDefaults.standard.string(forKey: RemoteClient.hostAliasKey) ?? ""
        guard RemoteHost.isValidAlias(alias) else { return nil }
        guard let fetch = remoteUsage, fetch.alias == alias else {
            return String(localized: "Getting figures from \(alias)…", bundle: L10n.bundle)
        }
        switch fetch.outcome {
        case .summary:
            guard let contribution = remoteContribution else { return nil }
            if !contribution.isComparable {
                return String(localized: "\(alias) is in another time zone; not added", bundle: L10n.bundle)
            }
            if !contribution.isCurrent {
                return String(localized: "Today's figures are not both in yet; today not added", bundle: L10n.bundle)
            }
            return nil
        case .notReady:
            return String(localized: "\(alias) is still counting; not added", bundle: L10n.bundle)
        case .unsupported, .incompatibleVersion:
            return String(localized: "\(alias) runs an older version; not added", bundle: L10n.bundle)
        case .endpointUnavailable:
            return String(localized: "Remote control is off on \(alias); not added", bundle: L10n.bundle)
        case .unreachable:
            return String(localized: "Can't reach \(alias); not added", bundle: L10n.bundle)
        case .failed:
            return String(localized: "Couldn't read \(alias)'s figures; not added", bundle: L10n.bundle)
        }
    }

    /// The reply to add, only while it still belongs to the configured host.
    var remoteContribution: RemoteContribution? {
        let alias = UserDefaults.standard.string(forKey: RemoteClient.hostAliasKey) ?? ""
        guard let fetch = remoteUsage, fetch.alias == alias, case .summary(let summary) = fetch.outcome else { return nil }
        // The zone this Mac's own day keys were computed in, not the one it
        // may have moved to since: only those keys are what gets added.
        return CombinedCost.contribution(summary, localTimeZoneId: statsTimeZoneId,
                                         localToday: CombinedCost.dayString(Date()), localStatsDay: statsDay)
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
                    error: error,
                    extraUsageOn: accountUsage[account.id]?.extraUsage?.isEnabled
                )
            }
        )
    }
}

struct RemoteUsageFetch {
    let alias: String
    let outcome: RemoteUsageOutcome
}
