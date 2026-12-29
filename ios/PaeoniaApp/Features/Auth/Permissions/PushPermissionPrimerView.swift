import SwiftUI

/// Shows what notifications are for before iOS asks for permission.
/// After "Not now" the app asks once more, on a later day, and never again after
/// that (`RootPairingPermissionPrimerCoordinator`).
struct PushPermissionPrimerView: View {
    enum Ask {
        /// The first ask, after the person first sends their partner something.
        case afterSharing
        /// The one later ask, right after an answer the partner has not answered yet.
        case whileWaitingForPartner
    }

    let ask: Ask
    let partnerName: String
    let onEnable: () -> Void
    let onNotNow: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.pageCardCoversPage) private var coversPage
    @AccessibilityFocusState private var readsTitle: Bool

    var body: some View {
        ViewThatFits(in: .vertical) {
            offer
            ScrollView { offer }
                .scrollIndicators(.hidden)
        }
        .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
        // Container margins are left out when the card is measured, which made it a line too short.
        .padding(.horizontal, PaeoniaSpacing.space16)
        .padding(.vertical, PaeoniaSpacing.space8)
        // The tabs stand beside the card on an iPhone Duo, and stay in reach while it covers the page.
        .background(.paeoniaBackgroundPrimary, ignoresSafeAreaEdges: coversPage ? [.top, .leading, .bottom] : .all)
        // It comes by itself, over what VoiceOver was reading.
        .task { readsTitle = true }
    }

    private var offer: some View {
        PaeoniaCard(cornerRadius: PaeoniaRadius.standard) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                Text(title)
                    .font(PaeoniaTypography.sectionTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($readsTitle)
                Text(.notificationsPermissionPrimerSystem)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                actions
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var title: LocalizedStringResource {
        switch ask {
        case .afterSharing:
            .notificationsPermissionPrimerTitle(partnerName)
        case .whileWaitingForPartner:
            .notificationsPermissionPrimerWaitingTitle(partnerName)
        }
    }

    private var actions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space4))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        return layout {
            Button(action: onEnable) {
                Text(.notificationsPermissionPrimerEnable)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())

            Button(action: onNotNow) {
                Text(.notificationsPermissionPrimerNotNow)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
        }
    }
}

#if DEBUG
#Preview {
    Color.paeoniaBackgroundPrimary
        .sheet(isPresented: .constant(true)) {
            PushPermissionPrimerView(
                ask: .afterSharing,
                partnerName: "Riley",
                onEnable: {},
                onNotNow: {}
            )
        }
        .preferredColorScheme(.dark)
}

#Preview("While waiting for the partner") {
    Color.paeoniaBackgroundPrimary
        .sheet(isPresented: .constant(true)) {
            PushPermissionPrimerView(
                ask: .whileWaitingForPartner,
                partnerName: "Riley",
                onEnable: {},
                onNotNow: {}
            )
        }
        .preferredColorScheme(.dark)
}
#endif
