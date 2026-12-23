import SwiftUI

/// The phones are still checking the invitation. No profile, skip gesture,
/// completion announcement or celebration timeline belongs on this screen.
struct PairingConnectionHeart: View {
    let showsRetry: Bool
    /// A check of the keys is running. It holds back only Check again, so a check that hangs
    /// never keeps this person from signing out or deleting their account.
    var isChecking = false
    let signOut: () -> Void
    /// A wait that never ends, such as a partner who deleted their account meanwhile, must
    /// still let this person leave for good.
    var deleteAccount: (() -> Void)?
    let retry: () async -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PairingHeartTravel.self) private var travel: PairingHeartTravel?
    @State private var appeared = false
    @State private var checking = false

    var body: some View {
        PairingCelebrationStage(
            title: .encryptionWaitingCheckButton, showsAction: showsRetry,
            identifier: "pairing.connecting.refresh", action: checkAgain, isActionEnabled: !checking && !isChecking,
            signOut: showsRetry ? signOut : nil, deleteAccount: deleteAccount
        ) { field in
            ZStack {
                PairingCelebrationHeartCore()
                    .opacity(travel?.trip == nil ? 1 : 0)
                    .scaleEffect(field.initialHeartScale)
                    .animation(PaeoniaMotion.stateChange) {
                        $0.scaleEffect(appeared || reduceMotion ? 1 : 0.92)
                    }
                    .position(field.center)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(.encryptionInviteWaitTitle))
            .accessibilityIdentifier("pairing.connecting")
        }
        .animation(PaeoniaMotion.buttonPress, value: showsRetry)
        .pairingCelebrationColumn()
        .background {
            PaeoniaGlowBackground()
                .animation(PaeoniaMotion.stateChange) { $0.opacity(appeared ? 0 : 1) }
        }
        .background(.paeoniaBackgroundPrimary)
        .onAppear { appeared = true }
    }

    private func checkAgain() {
        guard !checking else { return }
        checking = true
        Task {
            await retry()
            checking = false
        }
    }
}

/// Reserve the button's space even while the phones are connecting. The heart
/// stays in the same spot when the particles appear and the skip gesture begins.
struct PairingCelebrationStage<Content: View>: View {
    let title: LocalizedStringResource
    let showsAction: Bool
    let identifier: String
    let action: () -> Void
    var isActionEnabled = true
    /// The button's tap has been answered, and it fades out.
    var isLeaving = false
    var signOut: (() -> Void)?
    var deleteAccount: (() -> Void)?
    @ViewBuilder let content: (PairingCelebrationParticleProjection) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            GeometryReader { proxy in
                let field = PairingCelebrationParticleProjection(size: proxy.size)
                content(field)
                    .anchorPreference(key: PairingHeartTarget.self, value: .bounds) { $0 }
                    .overlay(alignment: .bottom) {
                        if let signOut {
                            let halfHeart = field.initialHeartScale * PairingCelebrationTiming.heartSize / 2
                            let belowHeart = field.center.y + halfHeart + PaeoniaSpacing.space8
                            PairingWaitOptions(signOut: signOut, deleteAccount: deleteAccount)
                                .frame(height: max(0, proxy.size.height - belowHeart))
                                .transition(.opacity)
                        }
                    }
            }

            Button(action: action) {
                // A wrapped retry title and a one-line Continue need the same
                // space. The gift's own title matters only after the reveal.
                ZStack {
                    Text(.encryptionWaitingCheckButton).hidden()
                    Text(.pairingCelebrationGetStartedButton).hidden()
                    if showsAction { Text(title).contentTransition(.opacity) }
                }
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .accessibilityIdentifier(identifier)
            // The gift can finish loading after the button is up.
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: String(localized: title))
            .opacity(showsAction ? 1 : 0)
            .animation(PaeoniaMotion.stateChange) { $0.opacity(isLeaving ? 0 : 1) }
            .allowsHitTesting(showsAction && !isLeaving)
            .disabled(!showsAction || !isActionEnabled)
            .accessibilityHidden(true, isEnabled: !showsAction || isLeaving)
            .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
            .layoutPriority(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Below the heart, without moving it. Keep Sign out and Delete account in reach when
/// the message needs to scroll at larger text sizes.
private struct PairingWaitOptions: View {
    let signOut: () -> Void
    let deleteAccount: (() -> Void)?
    @State private var isConfirmingSignOut = false
    @State private var isConfirmingDelete = false

    var body: some View {
        ScrollView {
            VStack(spacing: PaeoniaSpacing.space4) {
                Text(.encryptionInviteWaitTitle)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    // The heart already reads the waiting message.
                    .accessibilityHidden(true)
                if let deleteAccount {
                    AccountActionLinks(
                        signOutTitle: .authSignOutButton,
                        onSignOut: { isConfirmingSignOut = true },
                        onDeleteAccount: { isConfirmingDelete = true }
                    )
                    .deleteAccountConfirmation(isPresented: $isConfirmingDelete, onDeleteAccount: deleteAccount)
                } else {
                    Button {
                        isConfirmingSignOut = true
                    } label: {
                        Text(.authSignOutButton)
                    }
                    .buttonStyle(PaeoniaQuietButtonStyle())
                    .accessibilityIdentifier("pairing.connecting.signOut")
                }
            }
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.bottom)
        .scrollBounceBehavior(.basedOnSize)
        .signOutConfirmation(isPresented: $isConfirmingSignOut, onSignOut: signOut)
    }
}

extension View {
    func pairingCelebrationColumn() -> some View {
        contentMargins(for: .container, edges: .horizontal)
            .padding(.top, PaeoniaSpacing.screenTopSpacing)
            .padding(.bottom, PaeoniaSpacing.space16)
            .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
