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
    @AppStorage("showFullEmail") private var showFullEmail = false
    @AppStorage(RemoteClient.hostAliasKey) private var remoteAlias = ""
    /// The card a dragged account would land on; its outline turns brand-coloured.
    @State private var dropTargetId: UUID?
    @State private var editingAccountId: UUID?
    @State private var editingLabel = ""
    /// Folded by default so the accounts are on the first screen.
    @AppStorage("usageSummaryExpanded") private var isSummaryExpanded = false
    /// Cards the user opened. Every card starts as two scannable lines; the
    /// active account's details are already in the popover header.
    @State private var openCardIds: Set<UUID> = []
    @AppStorage(UsageDisplaySetting.showsRemainingKey) private var showsRemainingUsage = false

    /// A login or switch is under way; the guards in AppState would skip any
    /// further click, so the buttons say so instead of silently doing nothing.
    private var isBusy: Bool { appState.isLoggingIn || appState.isSwitching }

    var body: some View {
        ScrollViewReader { proxy in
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

                    accountsHeader(proxy)

                    VStack(spacing: 8) {
                    percentColumnHeader
                    ForEach(appState.accounts) { account in
                        accountUsageCard(account: account, usage: appState.accountUsage[account.id])
                            .id(account.id)
                            .dropDestination(for: String.self) { items, _ in
                                dropTargetId = nil
                                guard let dragged = items.first.flatMap(UUID.init(uuidString:)) else { return false }
                                return withAnimation { appState.moveAccount(dragged, onto: account.id) }
                            } isTargeted: { targeted in
                                dropTargetId = targeted ? account.id : (dropTargetId == account.id ? nil : dropTargetId)
                            }
                    }
                    }

                    // Last updated
                    if let lastRefresh = appState.lastUsageRefresh {
                        HStack(spacing: 4) {
                            Spacer()
                            Image(systemName: "arrow.clockwise")
                                .font(.caption2)
                            Text("Last refreshed \(Text(lastRefresh, style: .relative)) ago")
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
            // One quiet line, so the list stays browsable while the browser is
            // up. The empty page shows the same state in place of its button.
            if appState.isLoggingIn && !appState.accounts.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    VStack(alignment: .leading, spacing: 1) {
                        if let name = reauthenticatingName {
                            Text(name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.textPrimary)
                                .lineLimit(1)
                            Text("Finish re-authenticating in your browser")
                        } else {
                            Text("Finish signing in to the new account in your browser")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, AppStyle.screenHorizontalPadding + 4)
                .padding(.vertical, 7)
                .background(.bar)
            }
        }
        }
    }

    /// Coming back from the browser, which sign-in is this page waiting for?
    private var reauthenticatingName: String? {
        appState.loggingInAccountId
            .flatMap { id in appState.accounts.first { $0.id == id } }
            .map { $0.effectiveDisplayName(obfuscated: !showFullEmail) }
    }

    /// Names the folded cards' one figure once, above the column it heads, so
    /// a 0% beside a 99% reads as the same kind of number without repeating
    /// the label on every row.
    @ViewBuilder
    private var percentColumnHeader: some View {
        if !appState.accountUsage.isEmpty {
            Text(showsRemainingUsage ? "Weekly left" : "Weekly used")
                .font(.caption2)
                .foregroundStyle(.textSecondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
                // Card edge + card padding + ⋯ (24) + 6 + switch slot (48)
                // + 4 + chevron (22) + 2 - optical 4: the percentages’ trailing edge.
                .padding(.trailing, AppStyle.screenHorizontalPadding + AppStyle.cardPadding + 102)
                .padding(.bottom, -4)
        }
    }

    /// Opens every card, or folds them all once every card is open.
    private var expandAllButton: some View {
        let allOpen = !appState.accounts.isEmpty
            && appState.accounts.allSatisfy { openCardIds.contains($0.id) }
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                openCardIds = allOpen ? [] : Set(appState.accounts.map(\.id))
            }
        } label: {
            Image(systemName: allOpen ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                .font(.caption.weight(.medium))
                .foregroundStyle(.textSecondary)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(allOpen ? "Collapse all" : "Expand all"))
        .accessibilityLabel(Text(allOpen ? "Collapse all" : "Expand all"))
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
        let today = appState.combinedToday
        let cost = today.remoteIncluded ? today.total : appState.costSummary.todayCost
        let weekly = appState.weeklyConsumptionSummary
        return HStack(spacing: 12) {
            if isSummaryExpanded {
                Text("Usage summary")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.textPrimary)
            } else {
                // Figures only with their labels; a bare "518%" reads as one
                // account's week. Where they do not fit, just the title.
                ViewThatFits(in: .horizontal) {
                    summaryFigures(cost: cost, weekly: weekly)
                    Text("Usage summary")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.textPrimary)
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

    private func summaryFigures(cost: Double, weekly: AppState.WeeklyConsumptionSummary) -> some View {
        HStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("Today, API-equivalent").font(.caption).foregroundStyle(.textSecondary)
                Text(cost >= 1 ? String(format: "$%.2f", cost) : String(format: "$%.4f", cost))
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(.textPrimary)
            }
            .fixedSize()
            if weekly.hasData {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("Weekly, all accounts").font(.caption).foregroundStyle(.textSecondary)
                    Text("\(Int(weekly.totalUtilization))%")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(.textPrimary)
                }
                .fixedSize()
            }
        }
    }

    private func accountsHeader(_ proxy: ScrollViewProxy) -> some View {
        let expired = appState.accounts.filter { isExpired($0) }
        return HStack(spacing: 6) {
            Text("Accounts")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.textSecondary)
                .textCase(.uppercase)
            Text("\(appState.accounts.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
            if let first = expired.first {
                // The other job this page has: find the account that needs a
                // sign-in, wherever it sits in a hand-sorted list.
                Button {
                    withAnimation { proxy.scrollTo(first.id, anchor: .top) }
                } label: {
                    Label("Needs re-auth \(expired.count)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.usageWarning)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.usageWarning.opacity(0.15)))
                }
                .buttonStyle(.plain)
                .help(Text("Show the account that needs re-authenticating"))
            }
            Spacer()
            expandAllButton
            if appState.isLoggingIn && appState.loggingInAccountId == nil {
                // In place of the button; the bottom notice carries the
                // progress and the next step.
                Text("Signing in...")
                    .font(.caption)
                    .foregroundStyle(.textSecondary)
            } else if !appState.isLoggingIn {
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
        let today = appState.combinedToday
        let cost = today.remoteIncluded ? today.total : appState.costSummary.todayCost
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
                Text(Self.formatCost(cost))
                    .font(.title.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.textPrimary)
            }
            remoteSplit(today)
        }
        .cardStyle()
        .sectionPadding()
    }

    static func formatCost(_ cost: Double) -> String {
        cost >= 1 ? String(format: "$%.2f", cost) : String(format: "$%.4f", cost)
    }

    /// One Mac's share, or "no record" when it kept none — never a made-up $0.
    static func share(_ cost: Double?) -> String {
        cost.map(formatCost) ?? String(localized: "no record", bundle: L10n.bundle)
    }

    /// "This Mac $a · host $b" when the remote Mac is added in, or why it is
    /// not; nothing when no remote Mac is configured.
    @ViewBuilder
    private func remoteSplit(_ today: CombinedToday) -> some View {
        if today.remoteIncluded {
            Text("This Mac \(Self.share(today.local)) · \(remoteAlias) \(Self.share(today.remote))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.textSecondary)
        } else if let note = appState.remoteUsageNote {
            Label(note, systemImage: "info.circle")
                .font(.caption2)
                .foregroundStyle(.textSecondary)
        }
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
        let combined = CombinedCost.activity(local: appState.activityStats, appState.remoteContribution)
        let stats = combined ?? appState.activityStats
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg")
                    .font(.subheadline)
                    .foregroundStyle(.brand)
                Text("Today's Activity")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if combined != nil {
                    Text("Incl. \(remoteAlias)")
                        .font(.caption2)
                        .foregroundStyle(.textSecondary)
                }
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

    /// The flag alone: a token can go missing while the last sample is kept.
    private func isExpired(_ account: Account) -> Bool {
        appState.accountUsageErrors[account.id]?.isExpired == true
    }

    private func toggleOpen(_ account: Account) {
        withAnimation(.easeInOut(duration: 0.18)) {
            if openCardIds.contains(account.id) { openCardIds.remove(account.id) } else { openCardIds.insert(account.id) }
        }
    }

    /// Two lines by default — name, the limit closest to running out, the
    /// action; then what state the account is in and whose it is. Opened, it
    /// lists every limit with its reset and the reading's age.
    private func accountUsageCard(account: Account, usage: UsageAPIResponse?) -> some View {
        let rows = usage?.displayWindows ?? []
        let errorState = usage == nil ? appState.accountUsageErrors[account.id] : nil
        let open = openCardIds.contains(account.id)
        return VStack(alignment: .leading, spacing: 10) {
            accountHeader(account, rows: rows, errorState: errorState,
                          extraUsageOn: usage?.extraUsage?.isEnabled == true, isOpen: open)
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    // Whose account this is, in full, where nothing competes for the line.
                    Text(accountSubtitle(account))
                        .font(.caption2)
                        .foregroundStyle(Color.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 26)
                        .padding(.top, -6)
                    if !rows.isEmpty {
                        UsageBarsView(rows: rows, sampledAt: appState.accountUsageSampledAt[account.id],
                                      extraUsageOn: usage?.extraUsage?.isEnabled == true,
                                      isExpired: isExpired(account))
                    } else if let errorState, !errorState.isExpired, !errorState.isRateLimited {
                        Text(errorState.message)
                            .font(.caption)
                            .foregroundStyle(.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 26)
                    }
                }
                .transition(.opacity)
            }
        }
        .cardStyle(border: dropTargetId == account.id ? .brand : (account.isActive ? .brand.opacity(0.55) : .cardBorder))
        .sectionPadding()
    }

    /// What used to be the Accounts tab, in the card header: the one action
    /// this card most needs (switch, or re-authenticate when expired), then
    /// everything less frequent behind one menu. Removal is last and needs
    /// opening the menu first, rather than a bare trash can beside "Switch".
    private func accountActions(_ account: Account, isExpired: Bool, isFull: Bool, isEditing: Bool) -> some View {
        HStack(spacing: 6) {
            if isEditing {
                // The text field needs the width; the menu below carries every action.
                EmptyView()
            } else if appState.isLoggingIn && appState.loggingInAccountId == account.id {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("Re-authenticating...")
                        .font(.caption)
                        .foregroundStyle(.textSecondary)
                }
                .fixedSize()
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
            } else {
                // A fixed slot, empty for the active or a full account, so the
                // percentages to its left line up down the list.
                ZStack(alignment: .trailing) {
                    if !account.isActive && !isFull {
                        Button("Switch") {
                            Task { await appState.switchTo(account) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(.brand)
                        .fixedSize()
                        .disabled(isBusy)
                    }
                }
                .frame(width: 48, alignment: .trailing)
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
                if !account.isActive && (isExpired || isEditing || isFull) {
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

    private func accountHeader(_ account: Account, rows: [UsageDisplayWindow], errorState: AppState.UsageErrorState?,
                               extraUsageOn: Bool, isOpen: Bool) -> some View {
        // Redrawn each minute, so a limit passing its reset frees the switch
        // button and the status line together, and "N min ago" keeps counting.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            accountHeaderContent(account, rows: rows, errorState: errorState,
                                 extraUsageOn: extraUsageOn, isOpen: isOpen, now: context.date)
        }
    }

    @ViewBuilder
    private func accountHeaderContent(_ account: Account, rows: [UsageDisplayWindow], errorState: AppState.UsageErrorState?,
                                      extraUsageOn: Bool, isOpen: Bool, now: Date) -> some View {
        let expired = isExpired(account)
        let blockedUntil = UsageResetSummary.blockedUntil(rows, now: now)
        // Full with no extra usage to fall back on: switching there would not help.
        let isFull = UsageResetSummary.isFull(rows, now: now) && !extraUsageOn
        let isEditing = editingAccountId == account.id
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 4) {
                // Reorder by dragging this; the whole card still takes the drop.
                Image(systemName: "line.3.horizontal")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
                    .draggable(account.id.uuidString)

                if isEditing {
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
                    HStack(spacing: 5) {
                        Text(account.effectiveDisplayName(obfuscated: !showFullEmail))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if account.isActive {
                            Badge(text: String(localized: "Active", bundle: L10n.bundle), color: .brand, style: .solid)
                        }
                    }
                    .layoutPriority(1)
                    .contentShape(Rectangle())
                    .onTapGesture { toggleOpen(account) }
                }

                Spacer(minLength: 6)

                if !isEditing {
                    // The folded card's one number, and the way to open it.
                    Button {
                        toggleOpen(account)
                    } label: {
                        HStack(spacing: 2) {
                            if !isOpen && !expired {
                                Group {
                                    if let headline = UsageResetSummary.headline(rows, now: now) {
                                        UsageMeter(row: headline, showsBar: false)
                                    } else {
                                        Text(verbatim: "—")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.textSecondary)
                                            .frame(maxWidth: .infinity, alignment: .trailing)
                                    }
                                }
                                .frame(width: 40, alignment: .trailing)
                            }
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(isOpen ? 180 : 0))
                                .frame(width: 22, height: 22)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(isOpen ? "Hide details" : "Show details"))
                    .accessibilityValue(folderValue(rows, isOpen: isOpen, expired: expired, now: now))
                }

                accountActions(account, isExpired: expired, isFull: isFull, isEditing: isEditing)
            }

            // Full card width, so the header's buttons never squeeze it.
            if let line = accountStatusLine(account, rows: rows, errorState: errorState, blockedUntil: blockedUntil,
                                            extraUsageOn: extraUsageOn, isOpen: isOpen, now: now) {
                line
                    .font(.caption2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 26)
            }
        }
    }

    /// What the folded button shows, for VoiceOver: "Weekly used 62%".
    private func folderValue(_ rows: [UsageDisplayWindow], isOpen: Bool, expired: Bool, now: Date) -> Text {
        guard !isOpen, !expired else { return Text(verbatim: "") }
        let label = Text(showsRemainingUsage ? "Weekly left" : "Weekly used")
        guard let headline = UsageResetSummary.headline(rows, now: now), let utilization = headline.utilization else {
            return label + Text(verbatim: " —")
        }
        return label + Text(verbatim: " ") + Text(UsagePalette.percentText(utilization, showsRemaining: showsRemainingUsage))
    }

    /// What state the account is in, said first and coloured by urgency, then
    /// whose it is. Folded cards rely on this line alone.
    private func accountStatusLine(_ account: Account, rows: [UsageDisplayWindow], errorState: AppState.UsageErrorState?,
                                   blockedUntil: Date?, extraUsageOn: Bool, isOpen: Bool, now: Date) -> Text? {
        let isFull = UsageResetSummary.isFull(rows, now: now)
        var status: Text?
        if isExpired(account) {
            status = Text("Session expired").foregroundColor(.usageWarning)
        } else if isFull, extraUsageOn, !isOpen {
            // Open, the footer says it instead.
            status = Text(blockedUntil.map { UsageResetSummary.fullWithExtraPhrase($0, now: now) }
                          ?? String(localized: "Full · on extra usage", bundle: L10n.bundle))
                .foregroundColor(.usageWarning)
        } else if isFull, !isOpen {
            status = Text(blockedUntil.map { UsageResetSummary.availablePhrase($0, now: now) }
                          ?? String(localized: "Full", bundle: L10n.bundle))
                .foregroundColor(.usageCritical)
        } else if let errorState {
            status = Text(errorState.isRateLimited ? "Usage unknown · rate limited" : "Usage unknown")
                .foregroundColor(.textSecondary)
        } else if rows.isEmpty {
            status = Text("Waiting for usage data...").foregroundColor(.textSecondary)
        }
        // Said before whose account it is, which truncates first.
        var parts: [Text] = status.map { [$0] } ?? []
        if extraUsageOn && !isFull {
            parts.append(Text("Extra usage on").foregroundColor(.usageWarning))
        }
        // Open cards say the age in their footer instead.
        if !isOpen, !rows.isEmpty,
           let sampledAt = appState.accountUsageSampledAt[account.id],
           let age = UsageResetSummary.agePhrase(sampledAt, now: now) {
            parts.append(Text(age).foregroundColor(.textSecondary))
        }
        // Open cards give the identity its own line below.
        if !isOpen {
            parts.append(Text(accountSubtitle(account)).foregroundColor(.textTertiary))
        }
        guard let first = parts.first else { return nil }
        return parts.dropFirst().reduce(first) { $0 + Text(" · ").foregroundColor(.textTertiary) + $1 }
    }

    /// "jac*@*.com · Max". The provider is named only when it is not Claude
    /// Code, which every card would otherwise repeat.
    private func accountSubtitle(_ account: Account) -> String {
        [account.displayEmail(obfuscated: !showFullEmail),
         account.provider == .claudeCode ? nil : account.provider.rawValue,
         account.displaySubscriptionType]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}
