import SwiftUI

#if DEBUG
extension EnvironmentValues {
    @Entry var encryptionAccountPreview: EncryptionAccessState?
}
#endif

/// A trusted device can approve another one before pairing or after a
/// subscription ends. Neither screen has the You tab.
struct EncryptionAccountButton: View {
    @Environment(PaeoniaBannerCenter.self) private var banners
    @State private var showingSettings = false
    #if DEBUG
    @Environment(\.encryptionAccountPreview) private var preview
    #endif

    var body: some View {
        if isReady {
            Button {
                showingSettings = true
            } label: {
                Text(.encryptionSettingsRowTitle)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.paeoniaAccentPrimary)
            .buttonStyle(.paeoniaPressableRow)
            .accessibilityIdentifier("encryption.account.open")
            .sheet(isPresented: $showingSettings) {
                NavigationStack {
                    settings
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                PaeoniaToolbarClose { showingSettings = false }
                                    .accessibilityIdentifier("encryption.account.close")
                            }
                        }
                }
                .paeoniaBanner(banners)
                .presentationBackground(.paeoniaBackgroundPrimary)
            }
        }
    }

    private var isReady: Bool {
        #if DEBUG
        if let preview { return preview.phase == .ready }
        #endif
        return EncryptionAccess.shared.state.phase == .ready
    }

    @ViewBuilder
    private var settings: some View {
        #if DEBUG
        if let preview {
            EncryptionSettingsView(model: .init(state: preview))
                .environment(\.encryptionCameraEnabled, false)
        } else {
            EncryptionSettingsScreen(access: .shared)
        }
        #else
        EncryptionSettingsScreen(access: .shared)
        #endif
    }
}
