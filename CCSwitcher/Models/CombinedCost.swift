import Foundation

/// What a remote Mac's `usage` reply adds to this Mac's figures. Nothing here
/// is stored: it is recomputed for display from this Mac's own summary and
/// the reply held in memory, so neither side's data can be overwritten.
struct RemoteContribution: Equatable {
    let summary: RemoteUsageSummary
    /// Same time zone, so a date means the same day on both Macs. Otherwise
    /// nothing is added; the figures are only shown side by side.
    let isComparable: Bool
    /// Both Macs' figures were computed for today here. Only then is today
    /// added up anywhere — today's card, today's row, today's activity.
    let isCurrent: Bool
    let localToday: String
}

/// Today on both Macs. A nil side kept no record today; `remoteIncluded` is
/// false when the other Mac's today could not be added at all.
struct CombinedToday: Equatable {
    let local: Double?
    let remote: Double?
    let remoteIncluded: Bool
    let models: [String: Double]
    let sessionCount: Int
    let totalTokens: Int

    var total: Double { (local ?? 0) + (remote ?? 0) }
}

/// One day of spend on both Macs. nil on a side: no record that day there.
struct CombinedDay: Identifiable, Equatable {
    let date: String
    let local: Double?
    let remote: Double?
    let models: [String]

    var id: String { date }
    var total: Double { (local ?? 0) + (remote ?? 0) }
}

enum CombinedCost {
    /// `localStatsDay`: the day this Mac's own figures were computed for (nil
    /// when unknown). A snapshot left over from yesterday on either side keeps
    /// today from being added.
    static func contribution(_ summary: RemoteUsageSummary?, localTimeZoneId: String,
                             localToday: String, localStatsDay: String?) -> RemoteContribution? {
        guard let summary else { return nil }
        let comparable = summary.timeZoneId == localTimeZoneId
        let current = comparable && summary.statsDay == localToday && localStatsDay == localToday
        return RemoteContribution(summary: summary, isComparable: comparable, isCurrent: current,
                                  localToday: localToday)
    }

    /// The remote day to add to a local date, or nil when there is none to add:
    /// different time zones, a day the reply had not finished, or today while
    /// either side's snapshot is not today's.
    static func remoteDay(_ date: String, _ contribution: RemoteContribution?) -> RemoteDailyCost? {
        guard let contribution, contribution.isComparable, date <= contribution.summary.statsDay else { return nil }
        if date == contribution.localToday && !contribution.isCurrent { return nil }
        return contribution.summary.daily.first { $0.date == date }
    }

    /// Today's spend on both Macs, for the two "today" cards.
    static func today(local: [DailyCost], contribution: RemoteContribution?, localToday: String) -> CombinedToday {
        let mine = local.first { $0.date == localToday }
        let included = contribution?.isCurrent == true
        let theirs = included ? remoteDay(localToday, contribution) : nil
        var models = mine?.modelBreakdown ?? [:]
        models.merge(theirs?.modelBreakdown ?? [:], uniquingKeysWith: +)
        return CombinedToday(local: mine?.totalCost, remote: theirs?.totalCost, remoteIncluded: included,
                             models: models,
                             sessionCount: (mine?.sessionCount ?? 0) + (theirs?.sessionCount ?? 0),
                             totalTokens: (mine?.totalTokens ?? 0) + (theirs?.totalTokens ?? 0))
    }

    /// Every day this Mac has spend on, plus the other Mac's days (it sends
    /// at most `usageHistoryDays` of them, none after `localToday`), newest first.
    static func days(local: [DailyCost], contribution: RemoteContribution?, localToday: String) -> [CombinedDay] {
        let localByDate = Dictionary(local.map { ($0.date, $0) }, uniquingKeysWith: { first, _ in first })
        var dates = Set(localByDate.keys)
        if let contribution, contribution.isComparable {
            dates.formUnion(contribution.summary.daily.map(\.date).filter { $0 <= localToday })
        }
        return dates.sorted(by: >).compactMap { date in
            let mine = localByDate[date]
            let theirs = remoteDay(date, contribution)
            // A remote day held back (today, not current) leaves nothing to show.
            if mine == nil && theirs == nil { return nil }
            let models = Set(mine?.modelBreakdown.keys.map { $0 } ?? [])
                .union(theirs?.modelBreakdown.keys.map { $0 } ?? [])
            return CombinedDay(date: date, local: mine?.totalCost, remote: theirs?.totalCost,
                               models: models.sorted())
        }
    }

    /// Spend over the last `count` calendar days up to `localToday`.
    static func total(lastDays count: Int, of days: [CombinedDay], localToday: String) -> Double {
        let start = dayString(byAdding: -(count - 1), to: localToday) ?? localToday
        return days.filter { $0.date >= start && $0.date <= localToday }.reduce(0) { $0 + $1.total }
    }

    /// Today's activity on both Macs, or nil when the reply is not for today.
    static func activity(local: ActivityStats, _ contribution: RemoteContribution?) -> ActivityStats? {
        guard let contribution, contribution.isCurrent else { return nil }
        let remote = contribution.summary.activity
        var combined = local
        combined.conversationTurns += remote.conversationTurns
        combined.activeCodingMinutes += remote.activeCodingMinutes
        combined.linesWritten += remote.linesWritten
        combined.modelUsage.merge(remote.modelUsage, uniquingKeysWith: +)
        return combined
    }

    /// "yyyy-MM-dd", as the session parser writes it: this Mac's time zone.
    static func dayString(_ date: Date, timeZone: TimeZone = .current) -> String {
        dayFormatter(timeZone).string(from: date)
    }

    static func dayString(byAdding days: Int, to day: String, timeZone: TimeZone = .current) -> String? {
        let formatter = dayFormatter(timeZone)
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        guard let date = formatter.date(from: day),
              let shifted = calendar.date(byAdding: .day, value: days, to: date) else { return nil }
        return formatter.string(from: shifted)
    }

    /// Configured exactly like the session parser's, so "today" here is the
    /// same string as the day keys in this Mac's cost summary.
    private static func dayFormatter(_ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
}
