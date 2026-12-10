import SwiftUI

/// Hover tooltip that works inside MenuBarExtra panels (where `.help()` doesn't).
private struct StatWithTooltip<Content: View>: View {
    let tooltip: LocalizedStringKey
    @ViewBuilder let content: Content
    @State private var isHovering = false
    @Environment(\.locale) private var locale

    var body: some View {
        content
            .onHover { isHovering = $0 }
            .popover(isPresented: $isHovering, arrowEdge: .bottom) {
                Text(tooltip)
                    .font(.caption)
                    .padding(8)
                    .frame(width: 200)
                    .environment(\.locale, locale)
            }
    }
}

/// Shows real usage limits from Claude API, one card per account.
struct UsageDashboardView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var menuBarConfig: MenuBarConfig
    @AppStorage("showFullEmail") private var showFullEmail = false
    @AppStorage(UsageDisplaySetting.showsRemainingKey) private var showsRemainingUsage = false
    /// The card a dragged account would land on; its outline turns brand-coloured.
    @State private var dropTargetId: UUID?
    @State private var editingAccountId: UUID?
    @State private var editingLabel = ""
    /// Folded by default so the accounts are on the first screen.
    @AppStorage("usageSummaryExpanded") private var isSummaryExpanded = false

    /// A login or switch is under way; the guards in AppState would skip any
    /// further click, so the buttons say so instead of silently doing nothing.
    private var isBusy: Bool { appState.isLoggingIn || appState.isSwitching }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if appState.accounts.isEmpty && appState.isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Loading usage data...")
                            .font(.caption)
                            .foregroundStyle(.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                } else if appState.accounts.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.system(size: 36))
                            .foregroundStyle(.textSecondary)
                        Text("No Accounts")
                            .font(.headline)
                        Text("Sign in to a Claude Code account to get started.")
                            .font(.caption)
                            .foregroundStyle(.textSecondary)
                            .multilineTextAlignment(.center)
                        // The only thing to do here, right under the line that says so.
                        addAccountSection
                            .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                    .sectionPadding()
                } else {
                    // Today's cost, activity and the cross-account weekly total,
                    // folded into one line by default so the first screen reaches
                    // the accounts — where the "switch" a 99% card calls for lives.
                    summarySection

                    accountsHeader

                    ForEach(appState.accounts) { account in
                        accountUsageCard(account: account, usage: appState.accountUsage[account.id])
                            .dropDestination(for: String.self) { items, _ in
                                dropTargetId = nil
                                guard let dragged = items.first.flatMap(UUID.init(uuidString:)) else { return false }
                                return withAnimation { appState.moveAccount(dragged, onto: account.id) }
                            } isTargeted: { targeted in
                                dropTargetId = targeted ? account.id : (dropTargetId == account.id ? nil : dropTargetId)
                            }
                    }

                    // Last updated
                    if let lastRefresh = appState.lastUsageRefresh {
                        HStack(spacing: 4) {
                            Spacer()
                            Image(systemName: "arrow.clockwise")
                                .font(.caption2)
                            Text(lastRefresh, style: .relative)
                        }
                        .font(.caption)
                        .foregroundStyle(.textSecondary)
                        .padding(.horizontal, 16)
                    }
                }
            }
            .padding(.vertical, 12)
            // Report this VStack's intrinsic height to MainMenuView so it can
            // size the popover frame to fit the Usage tab's content exactly.
            // See MainMenuView.swift for the measurement contract.
            .measureUsageContentHeight()
        }
        .safeAreaInset(edge: .bottom) {
            // The empty page shows the same state in place of its button.
            if appState.isLoggingIn && !appState.accounts.isEmpty {
                addAccountSection
                    .sectionPadding()
                    .padding(.vertical, 8)
                    .background(.bar)
            }
        }
    }

    // MARK: - Summary & Accounts Header

    private var summarySection: some View {
        VStack(spacing: 16) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { isSummaryExpanded.toggle() }
            } label: {
                summaryStrip
            }
            .buttonStyle(.plain)

            if isSummaryExpanded {
                todayCostBanner
                todayActivityCard
                weeklyTotalCard
            }
        }
    }

    /// Folded: today's cost and the weekly total across accounts, each named
    /// so the total is not read as one account's weekly figure. Expanded: just
    /// a title, so no number shows twice.
    private var summaryStrip: some View {
        let cost = appState.costSummary.todayCost
        let weekly = appState.weeklyConsumptionSummary
        return HStack(spacing: 12) {
            if isSummaryExpanded {
                Text("Usage summary")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.textPrimary)
            } else {
                // Labels where they fit; longer languages (de, fr) fall back to
                // icons — a fixed-size row wider than the popover widens the page.
                ViewThatFits(in: .horizontal) {
                    summaryFigures(cost: cost, weekly: weekly, labelled: true)
                    summaryFigures(cost: cost, weekly: weekly, labelled: false)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.textSecondary)
                .rotationEffect(.degrees(isSummaryExpanded ? 180 : 0))
        }
        .font(.subheadline)
        .lineLimit(1)
        .padding(.horizontal, AppStyle.cardPadding)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: AppStyle.cardCornerRadius)
                .fill(.cardFill)
                .strokeBorder(.cardBorder, lineWidth: 1)
        )
        .sectionPadding()
    }

    private func summaryFigures(cost: Double, weekly: AppState.WeeklyConsumptionSummary, labelled: Bool) -> some View {
        HStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if labelled {
                    Text("Today, API-equivalent").font(.caption).foregroundStyle(.textSecondary)
                } else {
                    Image(systemName: "dollarsign.circle").foregroundStyle(.brand)
                        .accessibilityLabel(Text("Today, API-equivalent"))
                }
                Text(cost >= 1 ? String(format: "$%.2f", cost) : String(format: "$%.4f", cost))
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(.textPrimary)
            }
            .fixedSize()
            if weekly.hasData {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if labelled {
                        Text("Weekly, all accounts").font(.caption).foregroundStyle(.textSecondary)
                    } else {
                        Image(systemName: "calendar.badge.clock").foregroundStyle(.brand)
                            .accessibilityLabel(Text("Weekly, all accounts"))
                    }
                    Text("\(Int(weekly.totalUtilization))%")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(.textPrimary)
                }
                .fixedSize()
            }
        }
    }

    private var accountsHeader: some View {
        HStack(spacing: 6) {
            Text("Accounts")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.textSecondary)
                .textCase(.uppercase)
            Text("\(appState.accounts.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
            Spacer()
            if !appState.isLoggingIn {
                Button {
                    Task { await appState.loginNewAccount() }
                } label: {
                    Label("Login New Account", systemImage: "plus")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.brand)
                }
                .buttonStyle(.plain)
                .disabled(appState.isSwitching)
            }
        }
        .padding(.horizontal, AppStyle.screenHorizontalPadding + 4)
        .padding(.top, 2)
        .padding(.bottom, -6)
    }

    // MARK: - Today Cost Banner

    private var todayCostBanner: some View {
        let cost = appState.costSummary.todayCost
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "dollarsign.circle")
                    .font(.subheadline)
                    .foregroundStyle(.brand)
                Text("Today's API-Equivalent Cost")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
            }

            StatWithTooltip(tooltip: Self.costDisclaimer) {
                Text(cost >= 1 ? String(format: "$%.2f", cost) : String(format: "$%.4f", cost))
                    .font(.title.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.textPrimary)
            }
        }
        .cardStyle()
        .sectionPadding()
    }

    private static let costDisclaimer: LocalizedStringKey = "Estimated API-equivalent cost of your Claude Code usage, for reference only."

    // MARK: - Weekly Consumption Total (all accounts)

    /// Sum of every account's 7-day utilization: "how much of my weekly quota
    /// across all accounts has already been consumed?" The total can exceed 100%
    /// because each account has its own independent weekly limit.
    private var weeklyTotalCard: some View {
        let summary = appState.weeklyConsumptionSummary
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "calendar.badge.clock")
                    .font(.subheadline)
                    .foregroundStyle(.brand)
                Text("Weekly usage across accounts")
                    .font(.subheadline.weight(.medium))
                Spacer()
                let accountsBadge = String(format: String(localized: "%lld/%lld in this cycle", bundle: L10n.bundle),
                                           summary.sampledAccountCount, summary.accountCount)
                Badge(text: accountsBadge, color: .textSecondary)
            }

            if summary.hasData {
                HStack(spacing: 0) {
                    StatWithTooltip(tooltip: Self.weeklyTotalDisclaimer) {
                        VStack(spacing: 3) {
                            Text("\(Int(summary.totalUtilization))%")
                                .font(.title.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.brand)
                            Text("Total")
                                .font(.caption2)
                                .foregroundStyle(.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    StatWithTooltip(tooltip: Self.weeklyAverageDisclaimer) {
                        VStack(spacing: 3) {
                            Text("\(Int(summary.averageUtilization))%")
                                .font(.title2.weight(.semibold).monospacedDigit())
                            Text("Average")
                                .font(.caption2)
                                .foregroundStyle(.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            } else {
                HStack {
                    Image(systemName: "hourglass")
                        .foregroundStyle(.secondary)
                    Text("Waiting for usage data...")
                        .font(.caption)
                        .foregroundStyle(.textSecondary)
                    Spacer()
                }
            }
        }
        .cardStyle()
        .sectionPadding()
    }

    private static let weeklyTotalDisclaimer: LocalizedStringKey = "Sum of every account's 7-day utilization. Each account has its own weekly quota, so the total can exceed 100%."
    private static let weeklyAverageDisclaimer: LocalizedStringKey = "Average 7-day utilization across the accounts that reported data."

    // MARK: - Today Activity Card

    private var todayActivityCard: some View {
        let stats = appState.activityStats
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg")
                    .font(.subheadline)
                    .foregroundStyle(.brand)
                Text("Today's Activity")
                    .font(.subheadline.weight(.medium))
                Spacer()
            }

            // Top stats row
            HStack(spacing: 0) {
                activityStat(icon: "bubble.left.and.bubble.right", value: "\(stats.conversationTurns)", label: "Turns",
                             tooltip: "Messages you sent to Claude Code today")
                activityStat(icon: "clock", value: stats.activeCodingTimeString, label: "Active",
                             tooltip: "Estimated total time Claude worked for you today. Parallel sessions stack. Idle gaps >10 min excluded. This is an approximation based on message timestamps, not exact.")
                activityStat(icon: "doc.text", value: "\(stats.linesWritten)", label: "Lines",
                             tooltip: "Estimated lines of code written by Claude via Edit/Write tools")
            }

            // Model usage row — same style as stats above
            HStack(spacing: 0) {
                modelStat(name: "Fable", count: stats.modelUsage["Fable"] ?? 0,
                          tooltip: "Claude Fable 5 — most powerful model, the new flagship tier")
                modelStat(name: "Opus", count: stats.modelUsage["Opus"] ?? 0,
                          tooltip: "Claude Opus 4 — most capable model, best for complex tasks")
                modelStat(name: "Sonnet", count: stats.modelUsage["Sonnet"] ?? 0,
                          tooltip: "Claude Sonnet 4 — balanced speed and capability")
                modelStat(name: "Haiku", count: stats.modelUsage["Haiku"] ?? 0,
                          tooltip: "Claude Haiku 4 — fastest model, best for simple tasks")
            }
        }
        .cardStyle()
        .sectionPadding()
    }

    private func activityStat(icon: String, value: String, label: LocalizedStringKey, tooltip: LocalizedStringKey) -> some View {
        StatWithTooltip(tooltip: tooltip) {
            VStack(spacing: 3) {
                Text(value)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                HStack(spacing: 3) {
                    Image(systemName: icon)
                        .font(.caption2)
                        .foregroundStyle(.textSecondary)
                    Text(label)
                        .font(.caption2)
                        .foregroundStyle(.textSecondary)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func modelStat(name: String, count: Int, tooltip: LocalizedStringKey) -> some View {
        StatWithTooltip(tooltip: tooltip) {
            VStack(spacing: 3) {
                Text("\(count)")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(count > 0 ? .primary : .quaternary)
                HStack(spacing: 3) {
                    Circle()
                        .fill(modelColor(name))
                        .frame(width: 7, height: 7)
                    Text(name)
                        .font(.caption2)
                        .foregroundStyle(count > 0 ? .tertiary : .quaternary)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func modelColor(_ name: String) -> Color {
        UsagePalette.model(name).adaptive
    }

    // MARK: - Per-Account Card

    private func accountUsageCard(account: Account, usage: UsageAPIResponse?) -> some View {
        let errorState = usage == nil ? appState.accountUsageErrors[account.id] : nil
        return VStack(alignment: .leading, spacing: 10) {
            accountHeader(account)
            if let usage = usage {
                usageBars(usage)
                extraUsageRow(usage.extraUsage)
            } else if let errorState {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: errorState.isRateLimited ? "timer" : (errorState.isExpired ? "exclamationmark.triangle" : "xmark.circle"))
                        .foregroundStyle(errorState.isRateLimited ? .textSecondary : (errorState.isExpired ? .usageWarning : .usageCritical))
                    // Expired: the header's primary button is the fix, so the
                    // row only names the state instead of pointing at a ↻.
                    Text(errorState.isExpired ? String(localized: "Session expired", bundle: L10n.bundle) : errorState.message)
                        .font(.caption)
                        .foregroundStyle(.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.top, 4)
            } else {
                // No sample yet (accounts are polled round-robin) - this is a
                // waiting state, not an error. The old hardcoded "Token expired"
                // text here made healthy accounts look broken.
                HStack {
                    Image(systemName: "hourglass")
                        .foregroundStyle(.secondary)
                    Text("Waiting for usage data...")
                        .font(.caption)
                        .foregroundStyle(.textSecondary)
                    Spacer()
                }
                .padding(.top, 4)
            }
            sampleAgeLabel(account)
        }
        .cardStyle(fill: account.isActive ? .cardFill : .cardFill, border: dropTargetId == account.id ? .brand : .cardBorder)
        .sectionPadding()
    }

    /// What used to be the Accounts tab, in the card header: the one action
    /// this card most needs (switch, or re-authenticate when expired), then
    /// everything less frequent behind one menu. Removal is last and needs
    /// opening the menu first, rather than a bare trash can beside "Switch".
    private func accountActions(_ account: Account, isExpired: Bool, isEditing: Bool) -> some View {
        HStack(spacing: 6) {
            if isEditing {
                // The text field needs the width; the menu below carries every action.
                EmptyView()
            } else if isExpired {
                Button {
                    reauthenticate(account)
                } label: {
                    Label("Re-authenticate", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(.usageWarning)
                .fixedSize()
                .disabled(isBusy)
            } else if !account.isActive {
                Button("Switch") {
                    Task { await appState.switchTo(account) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(.brand)
                .disabled(isBusy)
            }

            Menu {
                if !isEditing {
                    Button {
                        editingLabel = account.customLabel ?? ""
                        editingAccountId = account.id
                    } label: {
                        Label("Edit label", systemImage: "pencil")
                    }
                }
                // Whatever the header is not showing as its primary button.
                if !account.isActive && (isExpired || isEditing) {
                    Button("Switch") {
                        Task { await appState.switchTo(account) }
                    }
                    .disabled(isBusy)
                }
                if !isExpired || isEditing {
                    Button {
                        reauthenticate(account)
                    } label: {
                        Label("Re-authenticate (fix stale token)", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(isBusy)
                }
                Divider()
                Button(role: .destructive) {
                    Task { await appState.removeAccount(account) }
                } label: {
                    Label("Remove account", systemImage: "trash")
                }
                .disabled(isBusy)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.callout)
                    .foregroundStyle(.textSecondary)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(Text("More actions"))
        }
    }

    private func reauthenticate(_ account: Account) {
        Task { await appState.reauthenticateAccount(account) }
    }

    private func commitLabelEdit(_ account: Account) {
        appState.updateAccountLabel(account, label: editingLabel)
        editingAccountId = nil
    }

    // MARK: - Add Account

    @ViewBuilder
    private var addAccountSection: some View {
        if appState.isLoggingIn {
            VStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Waiting for browser login...")
                    .font(.caption)
                    .foregroundStyle(.textSecondary)
                Text("Complete the login in your browser, then return here.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .cardStyle()
        } else {
            Button {
                Task { await appState.loginNewAccount() }
            } label: {
                Label("Login New Account", systemImage: "person.badge.plus")
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.brand, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .disabled(appState.isSwitching)
        }
    }

    /// Accounts are polled round-robin (active + one other per cycle), so a
    /// card's numbers can be several cycles old — say so instead of letting a
    /// stale percentage render exactly like a live one. Hidden while the sample
    /// is fresh (< 90s); the relative text then counts up by itself.
    @ViewBuilder
    private func sampleAgeLabel(_ account: Account) -> some View {
        if let sampledAt = appState.accountUsageSampledAt[account.id],
           Date().timeIntervalSince(sampledAt) >= 90 {
            HStack(spacing: 3) {
                Image(systemName: "clock")
                    .font(.caption2)
                Text("Updated \(Text(sampledAt, style: .relative)) ago")
                    .font(.caption2)
            }
            .foregroundStyle(.textSecondary)
        }
    }

    @ViewBuilder
    private func accountHeader(_ account: Account) -> some View {
        let isExpired = appState.accountUsage[account.id] == nil && appState.accountUsageErrors[account.id]?.isExpired == true
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: 4) {
                // Reorder by dragging this; the whole card still takes the drop.
                Image(systemName: "line.3.horizontal")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
                    .draggable(account.id.uuidString)

                VStack(alignment: .leading, spacing: 2) {
                    if editingAccountId == account.id {
                        HStack(spacing: 6) {
                            TextField("Custom label", text: $editingLabel)
                                .textFieldStyle(.roundedBorder)
                                .font(.subheadline)
                                .onSubmit { commitLabelEdit(account) }
                            Button {
                                commitLabelEdit(account)
                            } label: {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.brand)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("Save label"))
                            Button {
                                editingAccountId = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.textSecondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("Cancel editing"))
                        }
                    } else {
                        HStack(spacing: 6) {
                            Text(account.effectiveDisplayName(obfuscated: !showFullEmail))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            if account.isActive {
                                Badge(text: String(localized: "Active", bundle: L10n.bundle), color: .brand, style: .solid)
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                accountActions(account, isExpired: isExpired, isEditing: editingAccountId == account.id)
            }

            // Full card width, so the header's buttons never squeeze it.
            Text(accountSubtitle(account))
                .font(.caption)
                .foregroundStyle(.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.leading, 26)
        }
    }

    /// "jac*@*.com · Claude Code · Max"
    private func accountSubtitle(_ account: Account) -> String {
        [account.displayEmail(obfuscated: !showFullEmail), account.provider.rawValue, account.displaySubscriptionType]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    @ViewBuilder
    private func usageBars(_ usage: UsageAPIResponse) -> some View {
        ForEach(usage.displayWindows) { row in
            usageRow(
                title: title(for: row),
                resetText: row.window.resetTimeString,
                utilization: row.utilization,
                kind: row.isSession ? .session : .weekly
            )
        }
    }

    /// "Session", "Weekly", or "Weekly · Fable" — the scope name comes from the
    /// API and is a product name, so it is appended rather than translated.
    private func title(for row: UsageDisplayWindow) -> String {
        let base = row.isSession
            ? String(localized: "Session", bundle: L10n.bundle)
            : String(localized: "Weekly", bundle: L10n.bundle)
        guard let scopeName = row.scopeName else { return base }
        return "\(base) · \(scopeName)"
    }

    @ViewBuilder
    private func extraUsageRow(_ extra: ExtraUsage?) -> some View {
        if let extra {
            let enabled = extra.isEnabled == true
            let iconColor: Color = enabled ? .usageWarning : .gray
            let statusColor: Color = enabled ? .usageWarning : .gray
            HStack(spacing: 6) {
                Image(systemName: enabled ? "bolt.fill" : "bolt.slash")
                    .font(.caption)
                    .foregroundStyle(iconColor)
                Text("Extra usage")
                    .font(.caption)
                    .foregroundStyle(.textSecondary)
                Spacer()
                Text(LocalizedStringKey(enabled ? "On" : "Off"))
                    .font(.caption)
                    .foregroundStyle(statusColor)
            }
        }
    }

    // MARK: - Usage Row

    private func usageRow(title: String, resetText: String?, utilization: Double?, kind: LimitBarKind) -> some View {
        // Colour still comes from the raw utilization, so "nearly out" reads
        // red in both display modes; only the filled length follows the setting.
        let fillColor = menuBarConfig.limitBarColor(for: kind, utilization: utilization ?? 0, context: .dashboard)
        let fill = UsagePalette.barFill(utilization, showsRemaining: showsRemainingUsage)

        return VStack(spacing: 5) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.textSecondary)
                Spacer()
                if let resetText {
                    Text("Resets in \(resetText)")
                        .font(.caption)
                        .foregroundStyle(.textSecondary)
                }
            }

            HStack(spacing: 8) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(.progressTrack)
                            .frame(height: 7)

                        if let fill {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(fillColor)
                                .frame(width: geo.size.width * fill, height: 7)
                        }
                    }
                }
                .frame(height: 7)

                Text(utilization.map { UsagePalette.percentText($0, showsRemaining: showsRemainingUsage) } ?? "—")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(fillColor)
                    .fixedSize()
                    .frame(minWidth: 34, alignment: .trailing)
            }
        }
    }
}
