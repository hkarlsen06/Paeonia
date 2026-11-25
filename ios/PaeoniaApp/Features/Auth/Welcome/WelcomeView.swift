import SwiftUI

/// The first signed-out screen. Under the wordmark, a partner's doodle draws itself
/// onto a Home Screen widget (`WelcomeWidgetDoodle`), and one line says that is what
/// the app does. Three choices lead on: start a couple, join a partner who invited
/// you, or sign back in. It is the first surface the cold-launch intro uncovers, so
/// its parts cascade in with `View.launchEntrance(order:)`.
///
/// "I was invited" opens the code sheet. A partner who installed from the invite web
/// page gets a Paste button for the link it copied instead. A saved code moves the flow
/// on to sign-in (`WelcomeFlowModel.inviteCodeSaved`).
struct WelcomeView: View {
    let model: WelcomeFlowModel
    let onSubmitInviteCode: (String) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isInviteSheetPresented = false
    /// What the person drew on the widget. The start button takes it to the first
    /// drawing. Coming back to this screen starts a fresh widget, since the doodle
    /// is on the drawing by then.
    @State private var doodle: WelcomeCarriedDoodle?

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView {
                    VStack(spacing: PaeoniaSpacing.space12) {
                        content
                        choices
                            .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                            .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
                            .padding(.bottom, PaeoniaSpacing.space16)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                regularContent
            }
        }
        .background(PaeoniaGlowBackground())
        .sheet(isPresented: $isInviteSheetPresented) {
            PairingCodeEntrySheet(
                title: .welcomeInviteCodeTitle,
                submitTitle: .welcomeInviteCodeContinue,
                submission: PairingCodeSubmission(accept: onSubmitInviteCode)
            )
        }
    }

    private var regularContent: some View {
        // The summary sits just above the buttons, and the widget is centered between
        // the wordmark and the summary. On a short screen the widget shrinks. When even
        // its smallest size does not fit, such as at large text sizes, the same content
        // scrolls and the spacers shrink to their minimum.
        ViewThatFits(in: .vertical) {
            content

            ScrollView {
                content
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            choices
                .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
                .padding(.top, PaeoniaSpacing.space12)
                .padding(.bottom, PaeoniaSpacing.space8)
                .background(alignment: .top) {
                    // Content scrolling under the buttons fades out instead of being
                    // cut off by a hard edge.
                    LinearGradient(
                        colors: [.paeoniaBackgroundPrimary.opacity(0), .paeoniaBackgroundPrimary],
                        startPoint: .top,
                        endPoint: .init(x: 0.5, y: 0.12)
                    )
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                }
                .launchEntrance(order: 2)
                .paeoniaBannerBottomEdge()
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            // The only logo in the signed-out flow. Later steps leave it out.
            PaeoniaWordmark(size: 28)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
                .launchEntrance(order: 0)

            Spacer(minLength: PaeoniaSpacing.space24)

            WelcomeWidgetDoodle(doodle: $doodle)
                // Takes the free height before the spacers, up to its own size.
                .layoutPriority(1)
                .launchEntrance(order: 1)

            Spacer(minLength: PaeoniaSpacing.space24)

            Text(.welcomeSummary)
                .font(PaeoniaTypography.welcomeSummary)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                // Narrower than the column, so the lines come out close in length.
                .frame(maxWidth: 300)
                .launchEntrance(order: 1)
        }
        .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
        .padding(.top, PaeoniaSpacing.screenTopSpacing)
        .padding(.bottom, PaeoniaSpacing.space24)
    }

    // MARK: Choices

    private var choices: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Button {
                model.chooseStart(carrying: doodle)
            } label: {
                Text(.welcomeStartButton)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .accessibilityIdentifier("welcome.start")

            invitedChoice

            Button(action: model.chooseReturning) {
                Text(.welcomeReturningButton)
                    .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.compactButtonHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
            .accessibilityIdentifier("welcome.returning")
        }
    }

    private var invitedChoice: some View {
        InviteLinkPasteChoice(
            minHeight: PaeoniaSpacing.buttonHeight,
            isButton: true,
            pasteIdentifier: "welcome.paste",
            onJoinLink: onSubmitInviteCode,
            openCodeSheet: openInviteSheet
        ) {
            Button(action: openInviteSheet) {
                Text(.welcomeInvitedButton)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
            .accessibilityIdentifier("welcome.invited")
        }
    }

    private func openInviteSheet() {
        isInviteSheetPresented = true
    }
}

#if DEBUG
#Preview {
    WelcomeView(
        model: WelcomeFlowModel(store: InMemoryWelcomeFlowStore()),
        onSubmitInviteCode: { _ in }
    )
    .environment(PaeoniaBannerCenter())
    .preferredColorScheme(.dark)
}
#endif
