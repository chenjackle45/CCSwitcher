import XCTest

final class CombinedCostTests: XCTestCase {
    private let zone = TimeZone.current.identifier

    private func local(_ date: String, _ cost: Double, models: [String: Double] = [:]) -> DailyCost {
        DailyCost(date: date, totalCost: cost, modelBreakdown: models, sessionCount: 1,
                  inputTokens: 0, outputTokens: 0, cacheWriteTokens: 0, cacheReadTokens: 0)
    }

    private func remote(_ date: String, _ cost: Double, models: [String: Double] = [:]) -> RemoteDailyCost {
        RemoteDailyCost(date: date, totalCost: cost, modelBreakdown: models, sessionCount: 1, totalTokens: 0)
    }

    private func summary(day: String, zone: String? = nil, daily: [RemoteDailyCost],
                         turns: Int = 0) -> RemoteUsageSummary {
        RemoteUsageSummary(timeZoneId: zone ?? self.zone, statsDay: day,
                           activity: RemoteActivity(conversationTurns: turns, activeCodingMinutes: 30,
                                                    linesWritten: 10, modelUsage: ["Opus": 2]),
                           daily: daily)
    }

    func testSameDayAddsBothSidesAndKeepsEachShare() {
        let reply = summary(day: "2026-12-11", daily: [remote("2026-12-11", 3), remote("2026-12-10", 1)])
        let c = CombinedCost.contribution(reply, localTimeZoneId: zone, localToday: "2026-12-11", localStatsDay: "2026-12-11")
        let days = CombinedCost.days(local: [local("2026-12-11", 2)], contribution: c, localToday: "2026-12-11")
        XCTAssertEqual(days.map(\.date), ["2026-12-11", "2026-12-10"])
        XCTAssertEqual(days[0].total, 5)
        XCTAssertEqual(days[0].local, 2)
        XCTAssertEqual(days[0].remote, 3)
        // A day only the other Mac recorded: nothing here, not $0 here.
        XCTAssertNil(days[1].local)
        XCTAssertEqual(days[1].total, 1)
    }

    func testAnotherTimeZoneIsNeverAdded() {
        let reply = summary(day: "2026-12-11", zone: zone == "UTC" ? "Asia/Tokyo" : "UTC",
                            daily: [remote("2026-12-11", 9)], turns: 4)
        let c = CombinedCost.contribution(reply, localTimeZoneId: zone, localToday: "2026-12-11", localStatsDay: "2026-12-11")
        XCTAssertEqual(c?.isComparable, false)
        let days = CombinedCost.days(local: [local("2026-12-11", 2)], contribution: c, localToday: "2026-12-11")
        XCTAssertEqual(days.map(\.total), [2])
        XCTAssertNil(CombinedCost.activity(local: ActivityStats(conversationTurns: 1), c))
    }

    /// The other Mac last scanned yesterday: yesterday's $9 and 4 turns stay
    /// yesterday's, and today here is this Mac's alone.
    func testAReplyFromYesterdayNeverCountsAsToday() {
        let reply = summary(day: "2026-12-10", daily: [remote("2026-12-10", 9)], turns: 4)
        let c = CombinedCost.contribution(reply, localTimeZoneId: zone, localToday: "2026-12-11", localStatsDay: "2026-12-11")
        XCTAssertEqual(c?.isCurrent, false)
        let days = CombinedCost.days(local: [local("2026-12-11", 2)], contribution: c, localToday: "2026-12-11")
        XCTAssertEqual(days.first { $0.date == "2026-12-11" }?.total, 2)
        XCTAssertEqual(days.first { $0.date == "2026-12-10" }?.total, 9)
        XCTAssertNil(CombinedCost.activity(local: ActivityStats(conversationTurns: 1), c))
    }

    /// This Mac's whole history stays listed, as before; the period cards
    /// count calendar days.
    func testLocalHistoryIsKeptAndPeriodsCountCalendarDays() {
        let reply = summary(day: "2026-12-11", daily: [remote("2026-11-12", 4)])
        let c = CombinedCost.contribution(reply, localTimeZoneId: zone, localToday: "2026-12-11", localStatsDay: "2026-12-11")
        let days = CombinedCost.days(local: [local("2026-11-01", 5)], contribution: c, localToday: "2026-12-11")
        XCTAssertEqual(days.map(\.date), ["2026-11-12", "2026-11-01"])
        XCTAssertEqual(CombinedCost.total(lastDays: 30, of: days, localToday: "2026-12-11"), 4)
        XCTAssertEqual(CombinedCost.total(lastDays: 7, of: days, localToday: "2026-12-11"), 0)
        let alone = CombinedCost.days(local: [local("2026-11-01", 5)], contribution: nil, localToday: "2026-12-11")
        XCTAssertEqual(alone.map(\.total), [5])
    }

    /// This Mac's figures were computed in another zone than the one it is in
    /// now: their day keys mean other hours, so nothing is added.
    func testLocalZoneChangeBeforeRescanRejectsRemoteDays() {
        let other = zone == "Asia/Taipei" ? "America/Los_Angeles" : "Asia/Taipei"
        let reply = summary(day: "2026-12-11", zone: other, daily: [remote("2026-12-11", 3)], turns: 2)
        // As the app passes it: the zone recorded with this Mac's scan.
        let c = CombinedCost.contribution(reply, localTimeZoneId: zone, localToday: "2026-12-11", localStatsDay: "2026-12-11")
        XCTAssertEqual(CombinedCost.today(local: [local("2026-12-11", 2)], contribution: c, localToday: "2026-12-11").total, 2)
        XCTAssertNil(CombinedCost.days(local: [local("2026-12-11", 2)], contribution: c, localToday: "2026-12-11")[0].remote)
        XCTAssertNil(CombinedCost.activity(local: ActivityStats(), c))
    }

    func testTodaysActivityAddsUp() {
        let reply = summary(day: "2026-12-11", daily: [], turns: 4)
        let c = CombinedCost.contribution(reply, localTimeZoneId: zone, localToday: "2026-12-11", localStatsDay: "2026-12-11")
        let mine = ActivityStats(conversationTurns: 1, activeCodingMinutes: 5, linesWritten: 2,
                                 modelUsage: ["Opus": 1, "Haiku": 3])
        let both = CombinedCost.activity(local: mine, c)
        XCTAssertEqual(both?.conversationTurns, 5)
        XCTAssertEqual(both?.activeCodingMinutes, 35)
        XCTAssertEqual(both?.linesWritten, 12)
        XCTAssertEqual(both?.modelUsage, ["Opus": 3, "Haiku": 3])
    }

    // MARK: - Today

    private func today(local: [DailyCost], remoteDaily: [RemoteDailyCost], remoteDay: String = "2026-12-11",
                       localStatsDay: String? = "2026-12-11", localToday: String = "2026-12-11") -> (CombinedToday, [CombinedDay]) {
        let c = CombinedCost.contribution(summary(day: remoteDay, daily: remoteDaily), localTimeZoneId: zone,
                                          localToday: localToday, localStatsDay: localStatsDay)
        return (CombinedCost.today(local: local, contribution: c, localToday: localToday),
                CombinedCost.days(local: local, contribution: c, localToday: localToday))
    }

    /// A side with no record today is "no record", never a recorded $0.
    func testTodaySplitDistinguishesMissingFromRecordedZero() {
        let onlyMine = today(local: [local("2026-12-11", 2)], remoteDaily: []).0
        XCTAssertTrue(onlyMine.remoteIncluded)
        XCTAssertEqual(onlyMine.local, 2); XCTAssertNil(onlyMine.remote); XCTAssertEqual(onlyMine.total, 2)

        let onlyTheirs = today(local: [], remoteDaily: [remote("2026-12-11", 3)]).0
        XCTAssertNil(onlyTheirs.local); XCTAssertEqual(onlyTheirs.remote, 3); XCTAssertEqual(onlyTheirs.total, 3)

        let recordedZero = today(local: [local("2026-12-11", 2)], remoteDaily: [remote("2026-12-11", 0)]).0
        XCTAssertEqual(recordedZero.remote, 0); XCTAssertEqual(recordedZero.total, 2)
    }

    /// This Mac's figures are still yesterday's (no scan since midnight) when
    /// the other Mac's fresh reply lands: today is not added anywhere.
    func testMidnightReplyDoesNotAddPreviousLocalSnapshot() {
        let (t, days) = today(local: [local("2026-12-10", 8)], remoteDaily: [remote("2026-12-11", 3)],
                              localStatsDay: "2026-12-10")
        XCTAssertFalse(t.remoteIncluded)
        XCTAssertNil(days.first { $0.date == "2026-12-11" })
        let c = CombinedCost.contribution(summary(day: "2026-12-11", daily: [], turns: 2), localTimeZoneId: zone,
                                          localToday: "2026-12-11", localStatsDay: "2026-12-10")
        XCTAssertNil(CombinedCost.activity(local: ActivityStats(conversationTurns: 4), c))
    }

    /// The other Mac's clock is already past midnight: its finished day is
    /// this Mac's today, which today's card leaves out, so today's row must too.
    func testRemoteDayAheadDoesNotContributeToLocalToday() {
        let (t, days) = today(local: [local("2026-12-11", 2)], remoteDaily: [remote("2026-12-11", 9)],
                              remoteDay: "2026-12-12")
        XCTAssertFalse(t.remoteIncluded)
        XCTAssertNil(days[0].remote)
        XCTAssertEqual(days[0].total, 2)
        XCTAssertEqual(CombinedCost.total(lastDays: 7, of: days, localToday: "2026-12-11"), 2)
        XCTAssertEqual(CombinedCost.total(lastDays: 30, of: days, localToday: "2026-12-11"), 2)
    }

    func testTodayDetailsAddUp() {
        let mine = DailyCost(date: "2026-12-11", totalCost: 2, modelBreakdown: ["fable": 2], sessionCount: 3,
                             inputTokens: 100, outputTokens: 0, cacheWriteTokens: 0, cacheReadTokens: 0)
        let theirs = RemoteDailyCost(date: "2026-12-11", totalCost: 3, modelBreakdown: ["fable": 1, "opus": 2],
                                     sessionCount: 2, totalTokens: 50)
        let t = today(local: [mine], remoteDaily: [theirs]).0
        XCTAssertEqual(t.models, ["fable": 3, "opus": 2])
        XCTAssertEqual(t.sessionCount, 5)
        XCTAssertEqual(t.totalTokens, 150)
    }

    func testModelNamesFromEitherSide() {
        let reply = summary(day: "2026-12-11", daily: [remote("2026-12-11", 1, models: ["opus": 1])])
        let c = CombinedCost.contribution(reply, localTimeZoneId: zone, localToday: "2026-12-11", localStatsDay: "2026-12-11")
        let days = CombinedCost.days(local: [local("2026-12-11", 1, models: ["haiku": 1])], contribution: c,
                                     localToday: "2026-12-11")
        XCTAssertEqual(days[0].models, ["haiku", "opus"])
    }

    func testNoReplyMeansThisMacAlone() {
        let days = CombinedCost.days(local: [local("2026-12-11", 2)], contribution: nil, localToday: "2026-12-11")
        XCTAssertEqual(days.map(\.total), [2])
        XCTAssertNil(days[0].remote)
    }

    // MARK: - Wire

    private func line(_ response: RemoteResponse) -> Data { response.encodedLine() }

    func testUsageRequestParses() throws {
        let data = try RemoteProtocol.encoder.encode(RemoteRequest.usage())
        guard case .success(let request) = RemoteRequest.parse(data) else { return XCTFail() }
        XCTAssertEqual(request.op, .usage)
    }

    /// What a build without `usage` answers, verbatim: its decoder rejects the
    /// unknown op as malformed. That, and only that, reads as unsupported.
    func testOlderHostReadsAsUnsupported() {
        let oldReply = Data(#"{"v":1,"error":"malformed"}"#.utf8) + Data([0x0A])
        XCTAssertEqual(RemoteReply.interpretUsage(exitCode: 0, stdout: oldReply), .unsupported)
        XCTAssertEqual(RemoteReply.interpretUsage(exitCode: 255, stdout: Data()), .unreachable)
        XCTAssertEqual(RemoteReply.interpretUsage(exitCode: 1, stdout: Data()), .endpointUnavailable)
        XCTAssertEqual(RemoteReply.interpretUsage(exitCode: 0, stdout: Data("junk".utf8)), .failed)
        XCTAssertEqual(RemoteReply.interpretUsage(exitCode: 0, stdout: line(.failure(RemoteProtocol.notReadyError))), .notReady)
        XCTAssertEqual(RemoteReply.interpretUsage(exitCode: 0, stdout: line(.failure(RemoteProtocol.disabledError))), .endpointUnavailable)
        XCTAssertEqual(RemoteReply.interpretUsage(exitCode: 0, stdout: line(.failure("unsupportedVersion"))), .incompatibleVersion)
    }

    func testUsageReplyRoundTrips() {
        let reply = summary(day: "2026-12-11", daily: [remote("2026-12-11", 3)], turns: 4)
        let response = RemoteResponse(v: RemoteProtocol.version, status: nil, switchResult: nil, error: nil, usage: reply)
        guard case .summary(let decoded) = RemoteReply.interpretUsage(exitCode: 0, stdout: line(response)) else {
            return XCTFail()
        }
        XCTAssertEqual(decoded.statsDay, "2026-12-11")
        XCTAssertEqual(decoded.daily, reply.daily)
        XCTAssertEqual(decoded.activity, reply.activity)
    }

    /// A status reply from an older build has no `usage` key, and still reads.
    func testStatusReplyWithoutUsageStillDecodes() {
        let old = Data(#"{"v":1,"status":{"generatedAt":"2026-12-11T00:00:00Z","accounts":[]}}"#.utf8) + Data([0x0A])
        guard case .status = RemoteReply.interpretStatus(exitCode: 0, stdout: old) else { return XCTFail() }
    }
}
