import SwiftUI
import UIKit

/// The last signed-out step: Continue with Apple, Google or email, under a headline that says
/// why this person is signing in (`WelcomeSignInMode`). A picture shows what they sign in
/// for: the first drawing they made, on the widget of a Home Screen, or the welcome
/// peonies. Someone joining sees that their invite code is saved and can change it.
/// Under the buttons, one sentence says that continuing agrees to the terms, with
/// Support below it.
///
/// On the start path the drawing flies in from the canvas (`WelcomeFlowView`), and
/// `arrival` holds back the Home Screen and the rest until it has nearly landed.
struct WelcomeSignInStep: View {
    let mode: WelcomeSignInMode
    let isWorking: Bool
    /// The provider whose sign-in is running. Only that button shows a spinner.
    let signingInWith: AuthProvider?
    let onBack: () -> Void
    let onAppleSignIn: () -> Void
    let onGoogleSignIn: () -> Void
    /// Emails a sign-in code. Returns nil once it is on its way.
    let onSendEmailCode: (String) async -> EmailSignInError?
    /// Signs in with the emailed code. Returns nil once signed in.
    let onVerifyEmailCode: (String) async -> EmailSignInError?
    /// Saves a replacement invite code.
    let onSubmitInviteCode: (String) -> Void
    /// The first drawing that waits, for `.start`.
    var drawing: UIImage?
    var arrival: DrawingArrival = .landed

    @ScaledMetric(relativeTo: .body) private var scaledProviderHeight = PaeoniaSpacing.buttonHeight
    @State private var isInviteSheetPresented = false
    @State private var isEmailSheetPresented = false
    @State private var appleButtonContent: AppleSignInButtonContent?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact {
                ScrollView {
                    VStack(spacing: 0) {
                        content(fillsHeight: false)
                        signInActions.paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                regularContent
                    .paeoniaBottomBar(spacing: 0) { signInActions.onboardingBottomBarFade() }
            }
        }
        .screenEntranceGroup(isReady: restIsReady)
        .allowsHitTesting(restIsReady)
        .accessibilityHidden(true, isEnabled: !restIsReady)
        .closesOnSwipeRight(isEnabled: restIsReady && !isWorking, perform: onBack)
        .sheet(isPresented: $isInviteSheetPresented) {
            PairingCodeEntrySheet(
                title: .welcomeInviteCodeTitle,
                submitTitle: .welcomeInviteCodeContinue,
                submission: PairingCodeSubmission(accept: onSubmitInviteCode)
            )
        }
        .sheet(isPresented: $isEmailSheetPresented) {
            EmailSignInSheet(onSendCode: onSendEmailCode, onVerifyCode: onVerifyEmailCode)
        }
    }

    private var regularContent: some View {
        // The picture and the headline sit together in the middle of the height under
        // Back, with the picture as large as fits. When the step does not fit, such as
        // at large text sizes, the content scrolls with the headline first and a smaller
        // picture under it.
        ViewThatFits(in: .vertical) {
            content(fillsHeight: true)

            ScrollView {
                content(fillsHeight: false)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var signInActions: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            appleButton
            googleButton
            emailButton
            if mode == .joining {
                inviteCodeSavedRow
            }
            WelcomeSignInAgreement()
        }
        .padding(.top, PaeoniaSpacing.space12)
        .launchEntrance(order: 3)
    }

    /// `fillsHeight` puts the picture above the headline, grown into the free height up
    /// to its natural size. Otherwise the picture has a fixed height under the headline,
    /// except the Home Screen, which stays above it, where the drawing flew to.
    private func content(fillsHeight: Bool) -> some View {
        VStack(spacing: 0) {
            WelcomeBackButton(action: onBack)
                .disabled(isWorking)
                .accessibilityIdentifier("welcome.signIn.back")
                .launchEntrance(order: 0)

            if fillsHeight {
                Spacer(minLength: PaeoniaSpacing.space24)

                VStack(spacing: PaeoniaSpacing.space32) {
                    picture(fillsHeight: true)

                    heading
                        .launchEntrance(order: 2)
                }
                // The picture takes the free height before the spacers do.
                .layoutPriority(1)

                Spacer(minLength: PaeoniaSpacing.space24)
            } else {
                VStack(spacing: PaeoniaSpacing.space32) {
                    if showsHomeScreen {
                        picture(fillsHeight: false)
                    }

                    heading
                        .launchEntrance(order: 1)

                    if !showsHomeScreen {
                        picture(fillsHeight: false)
                    }
                }
                .padding(.top, PaeoniaSpacing.space24)
                .padding(.bottom, PaeoniaSpacing.space24)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var heading: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(title)
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("welcome.signIn.title")

            if let message {
                Text(message)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The headline, the buttons and Back come in once the drawing is nearly there.
    private var restIsReady: Bool {
        arrival >= .settling
    }

    private static let homeScreenMaxWidth: CGFloat = 260

    private var showsHomeScreen: Bool {
        mode == .start && drawing != nil
    }

    /// The drawing on the widget of a Home Screen when one waits, the peonies otherwise.
    /// `fillsHeight` grows it into the free height. Otherwise it has a fixed height.
    @ViewBuilder
    private func picture(fillsHeight: Bool) -> some View {
        if showsHomeScreen, let drawing {
            // Sized to the space it gets, so its ideal height stays small enough for the
            // step to fit without scrolling.
            GeometryReader { proxy in
                WidgetHomeScreenMock(drawing: drawing, arrival: arrival)
                    .frame(maxWidth: Self.homeScreenMaxWidth, maxHeight: proxy.size.height)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .frame(
                minHeight: fillsHeight ? 200 : nil,
                maxHeight: fillsHeight ? Self.homeScreenMaxWidth / WidgetHomeScreenMock.aspectRatio : nil
            )
            .frame(height: fillsHeight ? nil : 200)
        } else {
            WelcomeSignInPicture()
                .frame(minHeight: fillsHeight ? 180 : nil)
                .frame(height: fillsHeight ? nil : 200)
                .launchEntrance(order: fillsHeight ? 1 : 2)
        }
    }

    private var title: LocalizedStringResource {
        switch mode {
        case .start: FirstDrawingPurpose.waitsForPartner.landedTitle
        case .joining: .welcomeSignInJoiningTitle
        case .returning: .welcomeSignInReturningTitle
        }
    }

    private var message: LocalizedStringResource? {
        switch mode {
        case .start: .welcomeSignInDrawingMessage
        case .joining, .returning: nil
        }
    }
}

private extension WelcomeSignInStep {
    // MARK: Providers

    /// Apple's native title grows with button height. Scale all three together
    /// and keep space for the longest localized title on narrow phones.
    var providerHeight: CGFloat {
        min(max(scaledProviderHeight, PaeoniaSpacing.buttonHeight), PaeoniaSpacing.buttonHeight + PaeoniaSpacing.space8)
    }

    var appleButton: some View {
        AppleSignInButton(action: onAppleSignIn) { appleButtonContent = $0 }
            .frame(height: providerHeight)
            .overlay {
                if signingInWith == .apple {
                    RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
                        .fill(.white)
                        .overlay {
                            ProgressView()
                                .tint(.black)
                        }
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityShowsLargeContentViewer()
            .disabled(isWorking)
            .accessibilityValue(signingInWith == .apple ? Text(.commonLoading) : Text(verbatim: ""))
    }

    var googleButton: some View {
        Button(action: onGoogleSignIn) {
            SignInProviderLabel(
                title: .authSignInGoogleButton,
                buttonHeight: providerHeight,
                appleButtonContent: appleButtonContent
            ) {
                let side = 18 * providerHeight / PaeoniaSpacing.buttonHeight
                Image(.googleG)
                    .resizable()
                    .scaledToFit()
                    .frame(width: side, height: side)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(WelcomeSignInButtonStyle(height: providerHeight, isLoading: signingInWith == .google))
        .accessibilityShowsLargeContentViewer { Text(.authSignInGoogleButton) }
        .disabled(isWorking)
        .accessibilityIdentifier("auth.signIn.google")
    }

    var emailButton: some View {
        Button {
            isEmailSheetPresented = true
        } label: {
            SignInProviderLabel(
                title: .authSignInEmailButton,
                buttonHeight: providerHeight,
                appleButtonContent: appleButtonContent
            ) {
                // Resizable, so the symbol's ink fills its frame like the Google logo.
                let side = PaeoniaSpacing.space20 * providerHeight / PaeoniaSpacing.buttonHeight
                Image(systemName: "envelope")
                    .resizable()
                    .scaledToFit()
                    .frame(width: side, height: side)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(WelcomeSignInButtonStyle(height: providerHeight, isLoading: signingInWith == .email))
        .accessibilityShowsLargeContentViewer { Text(.authSignInEmailButton) }
        .disabled(isWorking)
        .accessibilityIdentifier("auth.signIn.email")
    }

    // MARK: Invite code

    var inviteCodeSavedRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space4) {
                inviteSavedLabel
                changeInviteCodeButton
            }

            VStack(spacing: 0) {
                inviteSavedLabel
                changeInviteCodeButton
            }
        }
        .frame(maxWidth: .infinity)
    }

    var inviteSavedLabel: some View {
        Label {
            Text(.welcomeInviteCodeSavedTitle)
        } icon: {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.paeoniaSuccess)
                .accessibilityHidden(true)
        }
        .font(PaeoniaTypography.bodyEmphasis)
        .foregroundStyle(.paeoniaTextPrimary)
        .accessibilityIdentifier("welcome.signIn.inviteSaved")
    }

    var changeInviteCodeButton: some View {
        Button {
            isInviteSheetPresented = true
        } label: {
            Text(.welcomeInviteCodeChange)
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .disabled(isWorking)
    }
}

/// What continuing agrees to, in one sentence where "Terms" and "Privacy policy" are
/// links, and Support under it. Everyone who signs in or makes an account passes it:
/// starting, joining with a code, and the email code sheet this step opens. The links
/// open in an in-app browser.
private struct WelcomeSignInAgreement: View {
    @State private var activeLink: LegalLink?

    var body: some View {
        VStack(spacing: 0) {
            Text(sentence)
                .foregroundStyle(.paeoniaTextSecondary)
                .tint(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                // The catalog's links name a page (`terms`, `privacy`) instead of a URL.
                .environment(\.openURL, OpenURLAction { url in
                    activeLink = LegalLink(rawValue: url.relativeString)
                    return .handled
                })
                .accessibilityIdentifier("welcome.signIn.agreement")

            Button {
                activeLink = .support
            } label: {
                Text(.authSignInSupport)
                    .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableRow)
            .foregroundStyle(.paeoniaTextSecondary)
            .accessibilityRemoveTraits(.isButton)
            .accessibilityAddTraits(.isLink)
        }
        .font(PaeoniaTypography.caption)
        .legalLinkSheet($activeLink)
    }

    /// The sentence with its links underlined, so they read as links in any colour.
    private var sentence: AttributedString {
        var sentence = AttributedString(localized: .authSignInAgreement)
        for run in sentence.runs where run.link != nil {
            sentence[run.range].underlineStyle = .single
        }
        return sentence
    }
}

/// An icon and a title lined up with Apple's button: the icon ends where Apple's logo
/// ends and the title starts where Apple's title starts, so every button has the same
/// gap between them. Until Apple's button has been measured, the icon sits beside the
/// centered title.
private struct SignInProviderLabel<Icon: View>: View {
    let title: LocalizedStringResource
    let buttonHeight: CGFloat
    let appleButtonContent: AppleSignInButtonContent?
    @ViewBuilder let icon: Icon

    /// Measured from the native title's cap height (20.8 pt at 52 pt).
    private var titleFont: UIFont {
        .systemFont(ofSize: buttonHeight * 0.4, weight: .medium)
    }

    var body: some View {
        Group {
            let iconWidth = PaeoniaSpacing.space20 * buttonHeight / PaeoniaSpacing.buttonHeight
            if let apple = appleButtonContent, apple.logoMaxX >= PaeoniaSpacing.space16 + iconWidth {
                // Apple's title edge is measured from its ink, so the text starts that
                // far left of it.
                let textMinX = apple.titleMinX - firstLetterBearing
                HStack(spacing: textMinX - apple.logoMaxX) {
                    // WelcomeSignInButtonStyle pads its label by space16 on each side.
                    icon
                        .frame(width: apple.logoMaxX - PaeoniaSpacing.space16, alignment: .trailing)
                    Text(title)
                    Spacer(minLength: 0)
                }
            } else {
                HStack(spacing: PaeoniaSpacing.space8) {
                    icon
                    Text(title)
                }
            }
        }
        .font(Font(titleFont))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
    }

    /// How far right of the text's leading edge the first letter's ink starts.
    private var firstLetterBearing: CGFloat {
        let font = titleFont as CTFont
        var characters = Array(String(localized: title).prefix(1).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        guard !characters.isEmpty,
              CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count)
        else {
            return 0
        }
        return CTFontGetBoundingRectsForGlyphs(font, .horizontal, glyphs, nil, 1).minX
    }
}

/// The Google and email buttons. The label stays in place under the spinner during sign-in.
private struct WelcomeSignInButtonStyle: ButtonStyle {
    let height: CGFloat
    let isLoading: Bool

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)

        return configuration.label
            .font(PaeoniaTypography.button)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PaeoniaSpacing.space16)
            .padding(.vertical, PaeoniaSpacing.space12)
            .frame(maxWidth: .infinity, minHeight: height)
            .foregroundStyle(.paeoniaTextPrimary)
            .modifier(PaeoniaButtonLoadingModifier(isLoading: isLoading, spinnerColor: .paeoniaTextPrimary))
            .background(Color.paeoniaSurfacePrimary, in: shape)
            .overlay {
                shape.strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault)
            }
            .opacity(isEnabled || isLoading ? 1 : 0.5)
            .paeoniaPressFeedback(configuration.isPressed && !isLoading)
            .contentShape(shape)
            .allowsHitTesting(!isLoading)
    }
}

#if DEBUG
#Preview {
    PaeoniaScreenFrame {
        WelcomeSignInStep(
            mode: .start,
            isWorking: false,
            signingInWith: nil,
            onBack: {},
            onAppleSignIn: {},
            onGoogleSignIn: {},
            onSendEmailCode: { _ in nil },
            onVerifyEmailCode: { _ in nil },
            onSubmitInviteCode: { _ in },
            drawing: UIImage(resource: .placeholderSketch)
        )
    }
    .preferredColorScheme(.dark)
}
#endif
