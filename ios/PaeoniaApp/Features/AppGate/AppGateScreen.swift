import SwiftUI

/// Shown instead of the app while the operator has paused it or this version is too old.
struct AppGateScreen: View {
    let gate: AppGate

    @Environment(\.openURL) private var openURL

    private static let appStoreURL = URL(string: "https://apps.apple.com/app/id6779833892")!

    var body: some View {
        ZStack {
            Color.paeoniaBackgroundPrimary.ignoresSafeArea()
            content
                .padding(.vertical, PaeoniaSpacing.space20)
                .contentMargins(for: .container, edges: .horizontal)
        }
        .accessibilityIdentifier("appGate.screen")
    }

    @ViewBuilder
    private var content: some View {
        switch gate {
        case .open:
            EmptyView()
        case .update:
            PaeoniaEmptyStateView(
                title: .appGateUpdateTitle,
                message: .appGateUpdateMessage,
                systemImage: "arrow.down.app"
            ) {
                Button {
                    openURL(Self.appStoreURL)
                } label: {
                    Text(.appGateUpdateButton)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .accessibilityIdentifier("appGate.update")
            }
        case .maintenance(let message):
            PaeoniaEmptyStateView(
                title: .appGateMaintenanceTitle,
                message: message.isEmpty ? nil : LocalizedStringResource("\(message)"),
                systemImage: "wrench.and.screwdriver"
            ) {
                PaeoniaSupportLink()
            }
        }
    }
}
