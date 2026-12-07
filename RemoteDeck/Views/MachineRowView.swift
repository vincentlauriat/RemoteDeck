import SwiftUI
import RemoteDeckCore

/// Sidebar row: kind symbol, name, host in SF Mono, star for favorites, and the status dot on the
/// trailing side for watched machines (T4.5: green online, red offline, grey unknown).
struct MachineRowView: View {
    @Environment(AppSettings.self) private var settings
    let machine: Machine
    /// AppFlow › Connect: row spinner while its session connects.
    var isConnecting = false
    var status: StatusPresentation = .notWatched

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: machine.kindValue.symbolName)
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityLabel(settings.t(machine.kindValue.titleKey))
            VStack(alignment: .leading, spacing: 1) {
                Text(machine.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                Text(address)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if isConnecting {
                ProgressView().controlSize(.small)
            }
            if machine.isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.yellow)
                    .accessibilityLabel(settings.t("field_favorite"))
            }
            if status.showsSidebarDot {
                StatusDotView(presentation: status)
            }
        }
        .frame(minHeight: 28)
    }

    private var address: String { machine.displayAddress(omittingDefaultPort: true) }
}
