import SwiftUI

/// Another Mac's accounts, read and switched over SSH. Shown only once a host
/// alias is set; the only action is switching, and it always runs over there.
struct RemoteDashboardView: View {
    @AppStorage(RemoteClient.hostAliasKey) private var alias = ""
    @State private var outcome: RemoteStatusOutcome?
    @State private var isLoading = false
    @State private var switchingId: UUID?
    @State private var notice: String?
    /// Bumped whenever the host is picked again, so a late answer from an
    /// earlier pick — even of the same alias — never lands on the current one.
    @State private var selection = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                header
                if let notice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .sectionPadding()
                }
                content
            }
            .padding(.vertical, 12)
        }
        .task(id: alias) {
            // A reading taken from another host must never sit under this name.
            selection += 1
            outcome = nil
            notice = nil
            switchingId = nil
            isLoading = false
            await load()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "desktopcomputer")
                .foregroundStyle(.textSecondary)
            Text(alias)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            if case .status(let status) = outcome {
                Text("Updated \(Text(status.generatedAt, style: .relative)) ago")
                    .font(.caption2)
                    .foregroundStyle(.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
            if isLoading {
                ProgressView().controlSize(.mini)
            } else {
                Button {
                    Task { await load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.textSecondary)
                .disabled(switchingId != nil)
                .accessibilityLabel(Text("Refresh"))
            }
        }
        .sectionPadding()
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch outcome {
        case nil:
            if isLoading {
                Text("Connecting…")
                    .font(.caption)
                    .foregroundStyle(.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .sectionPadding()
            }
        case .unreachable:
            problem(String(localized: "Could not reach \(alias) over SSH.", bundle: L10n.bundle),
                    hint: String(localized: "Check that “ssh \(alias)” works in Terminal without asking for a password.", bundle: L10n.bundle))
        case .endpointUnavailable:
            problem(String(localized: "\(alias) is not accepting remote control.", bundle: L10n.bundle),
                    hint: String(localized: "On that Mac, update CCSwitcher+ and turn on “Allow remote control over SSH” in Settings.", bundle: L10n.bundle))
        case .incompatibleVersion:
            problem(String(localized: "CCSwitcher+ on \(alias) is a different version.", bundle: L10n.bundle),
                    hint: String(localized: "Update CCSwitcher+ on both Macs.", bundle: L10n.bundle))
        case .failed:
            problem(String(localized: "Could not read \(alias).", bundle: L10n.bundle), hint: nil)
        case .status(let status):
            ForEach(status.accounts, id: \.id) { account in
                card(account, isActive: account.id == status.activeAccountId)
            }
        }
    }

    private func problem(_ message: String, hint: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.usageWarning)
            if let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .cardStyle()
        .sectionPadding()
    }

    private func card(_ account: RemoteAccountSnapshot, isActive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(account.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if isActive {
                    Badge(text: String(localized: "Active", bundle: L10n.bundle), color: .brand, style: .solid)
                }
                Spacer()
                if switchingId == account.id {
                    ProgressView().controlSize(.small)
                } else if !isActive {
                    Button("Switch") {
                        Task { await switchTo(account) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(.brand)
                    .disabled(switchingId != nil || isLoading)
                }
            }

            // Expired first: a kept sample may still sit under it, but the
            // sign-in needs fixing whatever the limits do.
            if account.error == .expired {
                Text(errorText(.expired))
                    .font(.caption)
                    .foregroundStyle(.usageWarning)
            }
            if let bars = account.bars {
                UsageBarsView(rows: bars, sampledAt: account.sampledAt, extraUsageOn: account.extraUsageOn,
                              isExpired: account.error == .expired)
            } else if let error = account.error {
                // Expired is already said above.
                if error != .expired {
                    Text(errorText(error))
                        .font(.caption)
                        .foregroundStyle(.textSecondary)
                }
            } else {
                Text("Waiting for usage data...")
                    .font(.caption)
                    .foregroundStyle(.textSecondary)
            }
        }
        .padding(12)
        .cardStyle(border: isActive ? .brand : .cardBorder)
        .sectionPadding()
    }

    private func errorText(_ error: RemoteAccountSnapshot.UsageError) -> String {
        switch error {
        case .expired: String(localized: "Session expired", bundle: L10n.bundle)
        case .rateLimited: String(localized: "Rate limited; retrying shortly", bundle: L10n.bundle)
        case .other: String(localized: "Usage unavailable", bundle: L10n.bundle)
        }
    }

    // MARK: - Actions

    private func load() async {
        let pick = selection
        isLoading = true
        let result = await RemoteClient.fetchStatus(alias: alias)
        guard selection == pick else { return }  // the host was picked again meanwhile
        outcome = result
        isLoading = false
    }

    private func switchTo(_ account: RemoteAccountSnapshot) async {
        let pick = selection
        switchingId = account.id
        notice = nil
        let result = await RemoteClient.switchAccount(account.id, alias: alias)
        guard selection == pick else { return }
        switchingId = nil
        notice = message(for: result, name: account.name)
        // Whatever the answer, show what the other Mac says now.
        await load()
    }

    private func message(for outcome: RemoteSwitchOutcome, name: String) -> String {
        switch outcome {
        case .result(.switched):
            String(localized: "Switched \(alias) to \(name).", bundle: L10n.bundle)
        case .result(.switchedButShadowed):
            String(localized: "Switched, but Claude Code on \(alias) signs in another way, so it will not use this account.", bundle: L10n.bundle)
        case .result(.alreadyActive):
            String(localized: "\(name) is already active on \(alias).", bundle: L10n.bundle)
        case .result(.busy):
            String(localized: "\(alias) is busy with another switch or a login. Try again shortly.", bundle: L10n.bundle)
        case .result(.unknownAccount):
            String(localized: "That account no longer exists on \(alias).", bundle: L10n.bundle)
        case .result(.failed):
            String(localized: "\(alias) could not switch. Open CCSwitcher+ there to see why.", bundle: L10n.bundle)
        case .unknown:
            String(localized: "No answer from \(alias), so the switch may or may not have happened. Showing its current state.", bundle: L10n.bundle)
        }
    }
}
