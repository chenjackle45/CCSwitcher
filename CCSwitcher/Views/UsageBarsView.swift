import SwiftUI

/// The limit bars of one account card, plus the one line that says when they
/// refill and how old the reading is. Shared by the Usage tab and the remote
/// tab so a remote account reads exactly like a local one.
///
/// Built for scanning eleven cards, not reading one: each limit is a single
/// line, a reset time shared by every bar is said once, and an account that
/// cannot be used right now says when it can.
struct UsageBarsView: View {
    /// Already in display order (`UsageAPIResponse.displayWindows`).
    let rows: [UsageDisplayWindow]
    let sampledAt: Date?
    /// A full account with extra usage on is still usable; its footer then
    /// says so. nil when not known (a remote host on an older build): the
    /// footer then only gives the reset time, promising neither.
    var extraUsageOn: Bool?
    /// The sign-in is gone and the sample is kept: refilling alone will not
    /// make the account usable, so the footer promises nothing.
    var isExpired = false

    /// Redrawn each minute, so every countdown and the reading's age keep
    /// moving while the popover stays open.
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            bars(now: context.date)
        }
    }

    private func bars(now: Date) -> some View {
        let shared = UsageResetSummary.sharedReset(of: rows)
        let runs = UsageResetSummary.resetRuns(rows)
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 10) {
                        titleColumn { Text(Self.title(for: row)) }
                        UsageMeter(row: row)
                    }
                    .accessibilityElement(children: .combine)
                    // When the bars refill at different times: once under each
                    // run of bars that refill together. Otherwise the footer
                    // says it once for all of them.
                    if shared == nil, let run = runs[index], let date = row.window.resetsAtDate {
                        HStack(spacing: 10) {
                            titleColumn { Text(verbatim: "") }
                            Text(run > 1 ? UsageResetSummary.groupResetPhrase(date, count: run, now: now)
                                         : UsageResetSummary.resetPhrase(date, now: now))
                                .font(.caption2)
                                .foregroundStyle(.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            footerLine(sharedReset: shared, now: now)
                .padding(.top, 2)
        }
    }

    /// As wide as the longest title on this card, so every bar starts at the
    /// same x and still takes all the width that is left (a Grid will not
    /// hand spare width to a flexible column).
    private func titleColumn(@ViewBuilder _ label: () -> Text) -> some View {
        ZStack(alignment: .leading) {
            ForEach(rows) { Text(Self.title(for: $0)).hidden() }
            label()
        }
        .font(.caption)
        .foregroundStyle(.textSecondary)
        .lineLimit(1)
        .fixedSize()
    }

    /// "Session", "Weekly", or "Weekly · Fable" — the scope name comes from the
    /// API and is a product name, so it is appended rather than translated.
    static func title(for row: UsageDisplayWindow) -> String {
        let base = row.isSession
            ? String(localized: "Session", bundle: L10n.bundle)
            : String(localized: "Weekly", bundle: L10n.bundle)
        guard let scopeName = row.scopeName else { return base }
        return "\(base) · \(scopeName)"
    }

    @ViewBuilder
    private func footerLine(sharedReset: Date?, now: Date) -> some View {
        let isFull = UsageResetSummary.isFull(rows, now: now)
        let blockedUntil = UsageResetSummary.blockedUntil(rows, now: now)
        let age = sampledAt.flatMap { UsageResetSummary.agePhrase($0, now: now) }
        if isFull || sharedReset != nil || age != nil {
            HStack(spacing: 4) {
                if isFull && (extraUsageOn == nil || isExpired) {
                    // Not known to be usable once it refills: only the reset.
                    if let date = blockedUntil {
                        Label(UsageResetSummary.resetPhrase(date, now: now), systemImage: "arrow.clockwise")
                    }
                } else if isFull && extraUsageOn == true {
                    // Full, but extra usage keeps it usable: say both.
                    Label(blockedUntil.map { UsageResetSummary.fullWithExtraPhrase($0, now: now) }
                          ?? String(localized: "Full · on extra usage", bundle: L10n.bundle),
                          systemImage: "bolt.fill")
                        .foregroundStyle(.usageWarning)
                } else if isFull {
                    // The one thing a full account needs to say: when it is
                    // back — or just that it is full, when no date is known.
                    Label(blockedUntil.map { UsageResetSummary.availablePhrase($0, now: now) }
                          ?? String(localized: "Full", bundle: L10n.bundle),
                          systemImage: "hourglass")
                        .foregroundStyle(.usageCritical)
                } else if let sharedReset {
                    Label(UsageResetSummary.resetPhrase(sharedReset), systemImage: "arrow.clockwise")
                }
                Spacer(minLength: 8)
                if let age { Text(age) }
            }
            .font(.caption2)
            .foregroundStyle(.textSecondary)
            .lineLimit(1)
        }
    }
}

/// One bar and its percentage, coloured by how close the limit is. Used for
/// every limit in an expanded card and for the single headline limit of a
/// folded one, so both read the same.
struct UsageMeter: View {
    let row: UsageDisplayWindow
    /// Off in a folded card's header, where the name needs the width and the
    /// coloured percentage already carries the reading.
    var showsBar = true
    @EnvironmentObject private var menuBarConfig: MenuBarConfig
    @AppStorage(UsageDisplaySetting.showsRemainingKey) private var showsRemainingUsage = false

    var body: some View {
        // Colour still comes from the raw utilization, so "nearly out" reads
        // red in both display modes; only the filled length follows the setting.
        let kind: LimitBarKind = row.isSession ? .session : .weekly
        let fillColor = menuBarConfig.limitBarColor(for: kind, utilization: row.utilization ?? 0, context: .dashboard)
        let fill = UsagePalette.barFill(row.utilization, showsRemaining: showsRemainingUsage)
        HStack(spacing: 8) {
            if showsBar {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.progressTrack)
                        if let fill {
                            Capsule()
                                .fill(fillColor)
                                .frame(width: max(geo.size.width * fill, fill > 0 ? 4 : 0))
                        }
                    }
                }
                .frame(height: 6)
            }
            Text(row.utilization.map { UsagePalette.percentText($0, showsRemaining: showsRemainingUsage) } ?? "—")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(fillColor)
                .fixedSize()
                .frame(minWidth: 36, alignment: .trailing)
        }
    }
}
