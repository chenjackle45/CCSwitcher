import SwiftUI

/// The limit bars of one account card. Shared by the Usage tab and the remote
/// tab so a remote account reads exactly like a local one.
struct UsageBarsView: View {
    /// Already in display order (`UsageAPIResponse.displayWindows`).
    let rows: [UsageDisplayWindow]
    @EnvironmentObject private var menuBarConfig: MenuBarConfig
    @AppStorage(UsageDisplaySetting.showsRemainingKey) private var showsRemainingUsage = false

    var body: some View {
        ForEach(rows) { row in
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
