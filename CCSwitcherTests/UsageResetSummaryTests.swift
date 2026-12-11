import XCTest

final class UsageResetSummaryTests: XCTestCase {
    private func iso(_ hours: Double) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(hours * 3600))
    }

    private func row(_ id: String, session: Bool = false, scope: String? = nil, used: Double, resetIn hours: Double) -> UsageDisplayWindow {
        UsageDisplayWindow(id: id, scopeName: scope, isSession: session, utilization: used, resetsAt: iso(hours))
    }

    // MARK: - Shared reset

    func testSharedResetWhenEveryRowRefillsTogether() {
        let rows = [row("w", used: 99, resetIn: 50), row("f", scope: "Fable", used: 80, resetIn: 50)]
        XCTAssertNotNil(UsageResetSummary.sharedReset(of: rows))
    }

    func testNoSharedResetWhenTimesDiffer() {
        let rows = [row("s", session: true, used: 40, resetIn: 2), row("w", used: 60, resetIn: 50)]
        XCTAssertNil(UsageResetSummary.sharedReset(of: rows))
    }

    // MARK: - Runs

    /// Session alone, then two weeklies refilling together: one line under the
    /// session, one "both" line under the second weekly, none under the first.
    func testResetRunsMarkTheLastRowOfEachRun() {
        let rows = [row("s", session: true, used: 40, resetIn: 2),
                    row("w", used: 60, resetIn: 50),
                    row("f", scope: "Fable", used: 48, resetIn: 50)]
        XCTAssertEqual(UsageResetSummary.resetRuns(rows), [0: 1, 2: 2])
    }

    func testResetRunsWithEveryRowDifferent() {
        let rows = [row("a", used: 1, resetIn: 1), row("b", used: 1, resetIn: 5), row("c", used: 1, resetIn: 9)]
        XCTAssertEqual(UsageResetSummary.resetRuns(rows), [0: 1, 1: 1, 2: 1])
    }

    // MARK: - Blocked

    func testBlockedUntilIgnoresModelScopedLimits() {
        let rows = [row("w", used: 40, resetIn: 50), row("f", scope: "Fable", used: 100, resetIn: 50)]
        XCTAssertNil(UsageResetSummary.blockedUntil(rows))
    }

    func testBlockedUntilTakesTheLatestFullAccountWideLimit() throws {
        let rows = [row("s", session: true, used: 100, resetIn: 2), row("w", used: 100, resetIn: 50)]
        let until = try XCTUnwrap(UsageResetSummary.blockedUntil(rows))
        XCTAssertEqual(until.timeIntervalSinceNow, 50 * 3600, accuracy: 5)
    }

    /// A full limit with no reset date: full, but no back-at time is promised.
    func testFullWithoutAResetDateIsFullWithNoBackAt() {
        let rows = [UsageDisplayWindow(id: "w", scopeName: nil, isSession: false, utilization: 100, resetsAt: nil)]
        XCTAssertTrue(UsageResetSummary.isFull(rows))
        XCTAssertNil(UsageResetSummary.blockedUntil(rows))
    }

    /// A kept sample whose full limit has already refilled is no longer full.
    func testFullLimitPastItsResetIsNotFull() {
        let rows = [row("w", used: 100, resetIn: -1)]
        XCTAssertFalse(UsageResetSummary.isFull(rows))
        XCTAssertNil(UsageResetSummary.blockedUntil(rows))
    }

    /// Two full limits, one without a date: no date for the whole account.
    func testNoBackAtWhenAnyFullLimitLacksADate() {
        let rows = [row("s", session: true, used: 100, resetIn: 2),
                    UsageDisplayWindow(id: "w", scopeName: nil, isSession: false, utilization: 100, resetsAt: nil)]
        XCTAssertTrue(UsageResetSummary.isFull(rows))
        XCTAssertNil(UsageResetSummary.blockedUntil(rows))
    }

    /// Steps under a minute apart must not chain rows minutes apart together.
    func testResetRunsMeasureFromTheRunStart() {
        let rows = [row("a", used: 1, resetIn: 10),
                    row("b", used: 1, resetIn: 10 + 50.0 / 3600),
                    row("c", used: 1, resetIn: 10 + 100.0 / 3600)]
        XCTAssertEqual(UsageResetSummary.resetRuns(rows), [1: 2, 2: 1])
    }

    /// The same sample stops counting as full once its reset time passes —
    /// what the header's once-a-minute redraw relies on.
    func testFullUntilTheResetThenNot() {
        let rows = [row("w", used: 100, resetIn: 1)]
        XCTAssertTrue(UsageResetSummary.isFull(rows, now: Date()))
        XCTAssertFalse(UsageResetSummary.isFull(rows, now: Date().addingTimeInterval(2 * 3600)))
    }

    /// A model limit without a display name is still model-scoped, so a full
    /// model limit cannot pass for the account-wide weekly.
    func testModelLimitWithoutDisplayNameStaysScoped() throws {
        let json = """
        {"limits":[
          {"kind":"weekly_all","percent":20,"resets_at":"\(iso(50))"},
          {"kind":"weekly_scoped","percent":100,"resets_at":"\(iso(50))","scope":{"model":{"id":"model-x"}}}
        ]}
        """
        let usage = try JSONDecoder().decode(UsageAPIResponse.self, from: Data(json.utf8))
        let rows = usage.displayWindows
        XCTAssertEqual(UsageResetSummary.headline(rows)?.utilization, 20)
        XCTAssertFalse(UsageResetSummary.isFull(rows))
    }

    /// Close to the reset it is not "now" yet; past it, a kept sample says so.
    func testMomentsAroundTheReset() {
        let now = Date()
        XCTAssertEqual(UsageResetSummary.moment(now.addingTimeInterval(45), now: now),
                       String(localized: "in under a minute", bundle: L10n.bundle))
        XCTAssertEqual(UsageResetSummary.resetPhrase(now.addingTimeInterval(-3 * 3600), now: now),
                       String(localized: "Reset time passed", bundle: L10n.bundle))
    }

    /// Past its weekly reset, a kept 100% is last week's: no figure until a
    /// new sample, and the account no longer counts as full.
    func testWeeklyFigureClearsOnceItsResetPasses() {
        let rows = [row("weekly_all-all-0", used: 100, resetIn: 1)]
        let later = Date().addingTimeInterval(2 * 3600)
        XCTAssertEqual(UsageResetSummary.headline(rows)?.utilization, 100)
        XCTAssertNil(UsageResetSummary.headline(rows, now: later))
        XCTAssertFalse(UsageResetSummary.isFull(rows, now: later))
    }

    /// An older remote host sends an unnamed model row; its id keeps the kind.
    func testUnnamedModelRowFromAnOlderHostStaysScoped() {
        let rows = [row("weekly_all-all-0", used: 20, resetIn: 50),
                    row("weekly_scoped-all-1", used: 100, resetIn: 50)]
        XCTAssertEqual(UsageResetSummary.headline(rows)?.utilization, 20)
        XCTAssertFalse(UsageResetSummary.isFull(rows))
    }

    // MARK: - Headline

    /// Folded cards all show the weekly figure, even when the session is fuller.
    func testHeadlineIsTheAccountWideWeekly() {
        let rows = [row("s", session: true, used: 90, resetIn: 2),
                    row("w", used: 20, resetIn: 50),
                    row("f", scope: "Fable", used: 95, resetIn: 50)]
        XCTAssertEqual(UsageResetSummary.headline(rows)?.id, "w")
    }

    /// No weekly reading: the column says "—" rather than a session figure.
    func testNoHeadlineWithoutAWeeklyRow() {
        let rows = [row("s", session: true, used: 90, resetIn: 2)]
        XCTAssertNil(UsageResetSummary.headline(rows))
    }

    // MARK: - Age

    func testAgeHiddenWhileFresh() {
        XCTAssertNil(UsageResetSummary.agePhrase(Date().addingTimeInterval(-60)))
        XCTAssertNotNil(UsageResetSummary.agePhrase(Date().addingTimeInterval(-300)))
    }
}
