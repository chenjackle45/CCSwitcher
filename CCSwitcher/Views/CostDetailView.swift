import SwiftUI

/// Full cost breakdown tab with today's card and daily history.
struct CostDetailView: View {
    @EnvironmentObject private var appState: AppState
    @AppStorage(RemoteClient.hostAliasKey) private var remoteAlias = ""

    /// Both Macs' days, or this Mac's alone when no remote reply applies.
    private var combinedDays: [CombinedDay] {
        CombinedCost.days(local: appState.costSummary.dailyCosts, contribution: appState.remoteContribution,
                          localToday: todayString())
    }

    private var hasRemote: Bool { appState.remoteContribution?.isComparable == true }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                todayCard
                periodSummaryCards
                dailyHistorySection
                pricingInfoSection
            }
            .padding(.vertical, 12)
        }
    }

    // MARK: - Summary Cards

    private var todayCard: some View {
        let summary = appState.costSummary
        let both = appState.combinedToday

        return VStack(spacing: 8) {
            HStack {
                Text("Today")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.textSecondary)
                Spacer()
                Text(todayDisplayDate())
                    .font(.caption2)
                    .foregroundStyle(.textSecondary)
            }

            Text(formatCost(both.remoteIncluded ? both.total : summary.todayCost))
                .font(.system(size: 36, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.textPrimary)

            if both.remoteIncluded {
                HStack(spacing: 12) {
                    sourceLegend(String(localized: "This Mac", bundle: L10n.bundle), share: both.local, color: .brand)
                    sourceLegend(remoteAlias, share: both.remote, color: Self.remoteColor)
                }
            } else if let note = appState.remoteUsageNote {
                Label(note, systemImage: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(.textSecondary)
            }

            if !both.models.isEmpty {
                Divider()
                VStack(spacing: 4) {
                    ForEach(both.models.sorted(by: { $0.value > $1.value }), id: \.key) { model, cost in
                        HStack {
                            Text(model)
                                .font(.caption2)
                                .foregroundStyle(.textSecondary)
                            Spacer()
                            Text(formatCost(cost))
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(.textSecondary)
                        }
                    }
                }

                HStack {
                    Label("\(both.sessionCount) sessions", systemImage: "terminal")
                        .font(.caption2)
                        .foregroundStyle(.textSecondary)
                    Spacer()
                    Text("\(formatTokenCount(both.totalTokens)) tokens")
                        .font(.caption2)
                        .foregroundStyle(.textSecondary)
                }
                .padding(.top, 2)
            }
        }
        .cardStyle()
        .sectionPadding()
    }

    private var periodSummaryCards: some View {
        let days = combinedDays
        let todayStr = todayString()
        let last7 = CombinedCost.total(lastDays: 7, of: days, localToday: todayStr)
        let last30 = CombinedCost.total(lastDays: 30, of: days, localToday: todayStr)

        return HStack(spacing: 10) {
            periodCard(title: "Last 7 Days", cost: last7)
            periodCard(title: "Last 30 Days", cost: last30)
        }
        .padding(.horizontal, 16)
    }

    private func periodCard(title: LocalizedStringKey, cost: Double) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.textSecondary)
            Text(formatCost(cost))
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity)
        .cardStyle()
    }

    // MARK: - Daily History

    private var dailyHistorySection: some View {
        let costs = combinedDays
        let maxCost = costs.map(\.total).max() ?? 1
        let shownTotal = costs.reduce(0) { $0 + $1.total }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Daily History")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.textSecondary)
                Spacer()
                Text("Total: \(formatCost(shownTotal))")
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(.textSecondary)
            }
            .padding(.horizontal, 16)

            if hasRemote {
                HStack(spacing: 12) {
                    sourceLegend(String(localized: "This Mac", bundle: L10n.bundle), color: .brand)
                    sourceLegend(remoteAlias, color: Self.remoteColor)
                    Spacer()
                }
                .padding(.horizontal, 16)
            }

            if costs.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "dollarsign.circle")
                        .font(.system(size: 32))
                        .foregroundStyle(.textSecondary)
                    Text("No cost data available")
                        .font(.subheadline)
                        .foregroundStyle(.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                VStack(spacing: 1) {
                    ForEach(costs) { day in
                        dailyRow(day: day, maxCost: maxCost)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func dailyRow(day: CombinedDay, maxCost: Double) -> some View {
        let isToday = day.date == todayString()
        let localRatio = maxCost > 0 ? (day.local ?? 0) / maxCost : 0
        let remoteRatio = maxCost > 0 ? (day.remote ?? 0) / maxCost : 0

        return HStack(spacing: 8) {
            Text(shortDate(day.date))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(isToday ? .brand : .secondary)
                .frame(width: 40, alignment: .leading)

            Text(formatCost(day.total))
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(isToday ? .brand : .primary)
                .frame(width: 56, alignment: .trailing)

            GeometryReader { geo in
                HStack(spacing: 1) {
                    if day.local != nil {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(hasRemote ? Color.brand : (isToday ? Color.brand : Color.usageNormal.opacity(0.6)))
                            .frame(width: max(2, geo.size.width * localRatio), height: 8)
                    }
                    if day.remote != nil {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Self.remoteColor)
                            .frame(width: max(2, geo.size.width * remoteRatio), height: 8)
                    }
                }
            }
            .frame(height: 8)
            .help(dayHelp(day))

            // Compact model breakdown
            Text(day.models.joined(separator: ", "))
                .font(.system(size: 8))
                .foregroundStyle(.textSecondary)
                .frame(width: 50, alignment: .trailing)
                .lineLimit(1)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(isToday ? .cardFillStrong : .clear)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    // MARK: - Pricing Info

    private var pricingInfoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("How We Calculate")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.textSecondary)
                Spacer()
            }
            .padding(.horizontal, 16)

            VStack(alignment: .leading, spacing: 10) {
                Text("Cost is computed from your local Claude Code session logs (jsonl files) under ~/.claude/projects/.")
                    .font(.caption2)
                    .foregroundStyle(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let v = VerifiedAgainst.load() {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption2)
                            .foregroundStyle(.brand)
                        Text("Verified against ccusage \(v.ccusageVersion) on \(v.verifiedOn) — \(v.windowDays)-day total matched to the cent.")
                            .font(.caption2)
                            .foregroundStyle(.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .cardStyle()
            .sectionPadding()
        }
    }

    // MARK: - Sources

    private static let remoteColor = Color.usageNormal.opacity(0.55)

    /// `share`: that Mac's figure, "no record" when it kept none; omitted
    /// for a plain colour key.
    private func sourceLegend(_ name: String, share: Double?? = .none, color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(share.map { "\(name) \(UsageDashboardView.share($0))" } ?? name)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.textSecondary)
                .lineLimit(1)
        }
    }

    /// Hover text: each Mac's share, and which one kept no record that day.
    private func dayHelp(_ day: CombinedDay) -> String {
        guard hasRemote else { return formatCost(day.total) }
        let mine = day.local.map(formatCost) ?? String(localized: "no record", bundle: L10n.bundle)
        let theirs = day.remote.map(formatCost) ?? String(localized: "no record", bundle: L10n.bundle)
        return String(localized: "This Mac \(mine) · \(remoteAlias) \(theirs)", bundle: L10n.bundle)
    }

    // MARK: - Helpers

    private func formatCost(_ cost: Double) -> String {
        if cost >= 1 {
            return String(format: "$%.2f", cost)
        } else {
            return String(format: "$%.4f", cost)
        }
    }

    private func formatTokenCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000)
        } else if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000)
        }
        return "\(count)"
    }

    private func todayString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private func todayDisplayDate() -> String {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return f.string(from: Date())
    }

    private func shortDate(_ dateStr: String) -> String {
        let parts = dateStr.split(separator: "-")
        guard parts.count == 3,
              let month = Int(parts[1]),
              let day = Int(parts[2]) else { return dateStr }
        return "\(month)/\(day)"
    }
}
