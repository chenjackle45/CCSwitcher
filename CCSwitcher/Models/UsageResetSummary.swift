import Foundation

/// How a card talks about time: one sentence per meaning, never
/// "Resets in Mon 6:00 PM".
enum UsageResetSummary {
    /// The reset every bar shares, if they all share one (within a minute).
    static func sharedReset(of rows: [UsageDisplayWindow]) -> Date? {
        let dates = rows.compactMap { $0.window.resetsAtDate }
        guard dates.count == rows.count, let first = dates.first else { return nil }
        return dates.allSatisfy { abs($0.timeIntervalSince(first)) < 60 } ? first : nil
    }

    /// Account-wide limits the sample shows used up and not yet refilled. A
    /// kept (rate-limited, polled-round-robin) sample may be past its reset;
    /// such a limit is no longer full. Model-scoped limits (Fable…) do not
    /// stop the account, so they do not count.
    private static func fullRows(_ rows: [UsageDisplayWindow], now: Date) -> [UsageDisplayWindow] {
        rows.filter { row in
            row.isAccountWide && (row.utilization ?? 0) >= 100
                && (row.window.resetsAtDate.map { $0 > now } ?? true)
        }
    }

    static func isFull(_ rows: [UsageDisplayWindow], now: Date = Date()) -> Bool {
        !fullRows(rows, now: now).isEmpty
    }

    /// When a full account can be used again: the latest refill among its full
    /// limits. nil when any of them has no reset time — then no date can be
    /// promised for the whole account.
    static func blockedUntil(_ rows: [UsageDisplayWindow], now: Date = Date()) -> Date? {
        let full = fullRows(rows, now: now)
        let dates = full.compactMap { $0.window.resetsAtDate }
        guard !full.isEmpty, dates.count == full.count else { return nil }
        return dates.max()
    }

    /// What a folded card shows: the account-wide weekly limit only, so every
    /// row in the list compares the same kind of number (nil → "—"). A full
    /// session limit still shows, through `blockedUntil`, in the status line.
    /// Also nil once that limit's reset has passed: the figure is last week's
    /// until a new sample arrives.
    static func headline(_ rows: [UsageDisplayWindow], now: Date = Date()) -> UsageDisplayWindow? {
        guard let row = rows.first(where: { !$0.isSession && $0.isAccountWide }) else { return nil }
        if let reset = row.window.resetsAtDate, reset <= now { return nil }
        return row
    }

    /// For each row that ends a run of consecutive rows refilling at the same
    /// time, the run's length; nil for the rows before it in the run.
    static func resetRuns(_ rows: [UsageDisplayWindow]) -> [Int: Int] {
        var result: [Int: Int] = [:]
        var start = 0
        for index in rows.indices {
            let next = index + 1
            // Measured from the run's first row, so small steps cannot chain
            // rows minutes apart into one "reset together" line.
            let sameAsNext = next < rows.count
                && rows[start].window.resetsAtDate.map { date in
                    rows[next].window.resetsAtDate.map { abs($0.timeIntervalSince(date)) < 60 } ?? false
                } ?? false
            if !sameAsNext {
                result[index] = index - start + 1
                start = next
            }
        }
        return result
    }

    static func groupResetPhrase(_ date: Date, count: Int, now: Date = Date()) -> String {
        guard date > now else { return String(localized: "Reset time passed", bundle: L10n.bundle) }
        return String(localized: "Above \(count) reset \(moment(date, now: now))", bundle: L10n.bundle)
    }

    /// A kept sample can outlive its reset; say so rather than "resets now".
    static func resetPhrase(_ date: Date, now: Date = Date()) -> String {
        guard date > now else { return String(localized: "Reset time passed", bundle: L10n.bundle) }
        return String(localized: "Resets \(moment(date, now: now))", bundle: L10n.bundle)
    }

    /// Full, but extra usage keeps the account usable: say both, and that the
    /// time is when the weekly limit refills, not when the account is back.
    static func fullWithExtraPhrase(_ date: Date, now: Date = Date()) -> String {
        String(localized: "Full · on extra usage · resets \(moment(date, now: now))", bundle: L10n.bundle)
    }

    static func availablePhrase(_ date: Date, now: Date = Date()) -> String {
        String(localized: "Full · back \(moment(date, now: now))", bundle: L10n.bundle)
    }

    /// Whole minutes, and only once a reading is old enough to matter (90 s):
    /// fresher ones would only add noise, and seconds never change a decision.
    /// Callers redraw it each minute (`TimelineView`) and pass that time.
    static func agePhrase(_ sampledAt: Date, now: Date = Date()) -> String? {
        let age = now.timeIntervalSince(sampledAt)
        guard age >= 90 else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = L10n.locale
        formatter.unitsStyle = .abbreviated
        let when = formatter.localizedString(fromTimeInterval: -(age / 60).rounded(.down) * 60)
        return String(localized: "Updated \(when)", bundle: L10n.bundle)
    }

    /// "in 3 h 20 min" within a day, "Mon 18:00" beyond it.
    static func moment(_ date: Date, now: Date = Date()) -> String {
        let remaining = date.timeIntervalSince(now)
        guard remaining >= 60 else { return String(localized: "in under a minute", bundle: L10n.bundle) }
        if remaining < 86_400 {
            let formatter = DateComponentsFormatter()
            formatter.unitsStyle = .abbreviated
            formatter.allowedUnits = remaining < 3600 ? [.minute] : [.hour, .minute]
            formatter.maximumUnitCount = 2
            var calendar = Calendar.current
            calendar.locale = L10n.locale
            formatter.calendar = calendar
            let span = formatter.string(from: remaining) ?? ""
            return String(localized: "in \(span)", bundle: L10n.bundle)
        }
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.setLocalizedDateFormatFromTemplate("EEEjmm")
        return formatter.string(from: date)
    }
}
