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
    var arrival: FirstDrawingArrival = .landed

    @State private var isInviteSheetPresented = false
    @State private var isEmailSheetPresented = false
    @State private var appleButtonContent: AppleSignInButtonContent?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView {
                    VStack(spacing: 0) {
                        content(fillsHeight: false)
                        signInActions.paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                regularContent
                    .paeoniaBottomBar(spacing: 0) { signInActions }
            }
        }
        .closesOnSwipeRight(isEnabled: !isWorking, perform: onBack)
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
            .scrollIndicators(.hidden)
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
        .screenEntrance(order: 3, isReady: restIsReady)
        .onboardingBottomBarFade()
    }

    /// `fillsHeight` puts the picture above the headline, grown into the free height up
    /// to its natural size. Otherwise the picture has a fixed height under the headline,
    /// except the Home Screen, which stays above it, where the drawing flew to.
    private func content(fillsHeight: Bool) -> some View {
        VStack(spacing: 0) {
            WelcomeBackButton(action: onBack)
                .disabled(isWorking)
                .accessibilityIdentifier("welcome.signIn.back")
                .screenEntrance(order: 0, isReady: restIsReady)

            if fillsHeight {
                Spacer(minLength: PaeoniaSpacing.space24)

                VStack(spacing: PaeoniaSpacing.space32) {
                    picture(fillsHeight: true)

                    heading
                        .screenEntrance(order: 2, isReady: restIsReady)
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
                        .screenEntrance(order: 1, isReady: restIsReady)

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
                .font(PaeoniaTypography.title)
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
                WidgetHomeScreenMock(drawing: drawing, hidesWidget: arrival < .landed)
                    .frame(maxWidth: Self.homeScreenMaxWidth, maxHeight: proxy.size.height)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .frame(
                minHeight: fillsHeight ? 200 : nil,
                maxHeight: fillsHeight ? Self.homeScreenMaxWidth / WidgetHomeScreenMock.aspectRatio : nil
            )
            .frame(height: fillsHeight ? nil : 200)
            // Fades only, because the flying picture aims at the drawing's place. It is
            // there well before the picture lands in it.
            // Slow to start, unlike other entrances, so it builds up behind the picture
            // as the picture slows into its place. The eye is on the picture.
            .animation(PaeoniaMotion.standardCurve(duration: 0.45)) {
                $0.opacity(arrival >= .settling ? 1 : 0)
            }
        } else {
            WelcomeSignInPicture()
                .frame(minHeight: fillsHeight ? 180 : nil)
                .frame(height: fillsHeight ? nil : 200)
                .screenEntrance(order: fillsHeight ? 1 : 2)
        }
    }

    private var title: LocalizedStringResource {
        switch mode {
        case .start: .welcomeDrawingLandedTitle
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

    // MARK: Providers

    private var appleButton: some View {
        AppleSignInButton(action: onAppleSignIn) { appleButtonContent = $0 }
            .frame(height: PaeoniaSpacing.buttonHeight)
            .overlay {
                if signingInWith == .apple {
                    RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous)
                        .fill(.white)
                        .overlay {
                            ProgressView()
                                .tint(.black)
                        }
                        .accessibilityLabel(Text(.commonLoading))
                }
            }
            .disabled(isWorking)
    }

    private var googleButton: some View {
        Button(action: onGoogleSignIn) {
            SignInProviderLabel(title: .authSignInGoogleButton, appleButtonContent: appleButtonContent) {
                Image(.googleG)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(WelcomeSignInButtonStyle(isLoading: signingInWith == .google))
        .disabled(isWorking && signingInWith != .google)
        .accessibilityIdentifier("auth.signIn.google")
    }

    private var emailButton: some View {
        Button {
            isEmailSheetPresented = true
        } label: {
            SignInProviderLabel(title: .authSignInEmailButton, appleButtonContent: appleButtonContent) {
                // Resizable, so the symbol's ink fills its frame like the Google logo.
                Image(systemName: "envelope")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(WelcomeSignInButtonStyle(isLoading: signingInWith == .email))
        .disabled(isWorking && signingInWith != .email)
        .accessibilityIdentifier("auth.signIn.email")
    }

    // MARK: Invite code

    private var inviteCodeSavedRow: some View {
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

    private var inviteSavedLabel: some View {
        Label {
            Text(.welcomeInviteCodeSavedTitle)
        } icon: {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.paeoniaAccentPrimary)
                .accessibilityHidden(true)
        }
        .font(PaeoniaTypography.bodyEmphasis)
        .foregroundStyle(.paeoniaTextPrimary)
        .accessibilityIdentifier("welcome.signIn.inviteSaved")
    }

    private var changeInviteCodeButton: some View {
        Button {
            isInviteSheetPresented = true
        } label: {
            Text(.welcomeInviteCodeChange)
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .disabled(isWorking)
    }
}

/// How far the first drawing has come on its way from the canvas into the sign-in step.
enum FirstDrawingArrival: Int, Comparable {
    /// A picture of it still covers the canvas, which fades out under it.
    case onCanvas
    /// The picture glides toward the widget's place over the plain background, so the
    /// drawing keeps the dark it had on the canvas.
    case gliding
    /// Nearly there and inside the Home Screen's outline, so the Home Screen, the
    /// headline and the buttons come in.
    case settling
    /// The widget shows the drawing itself.
    case landed

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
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
                .foregroundStyle(.paeoniaTextTertiary)
                .tint(.paeoniaTextSecondary)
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
            .foregroundStyle(.paeoniaTextTertiary)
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
    let appleButtonContent: AppleSignInButtonContent?
    @ViewBuilder let icon: Icon

    /// Apple's button sets its title in Medium at 0.4 of the button's height (20.8 pt
    /// at 52 pt, measured from its cap height) and ignores the person's text size, so
    /// these titles do the same and the three always match.
    private let titleFont = UIFont.systemFont(ofSize: PaeoniaSpacing.buttonHeight * 0.4, weight: .medium)

    var body: some View {
        Group {
            if let apple = appleButtonContent {
                // Apple's title edge is measured from its ink, so the text starts that
                // far left of it.
                let textMinX = apple.titleMinX - firstLetterBearing
                HStack(spacing: textMinX - apple.logoMaxX) {
                    // WelcomeSignInButtonStyle pads its label by space16 on each side.
                    icon
                        .frame(width: max(0, apple.logoMaxX - PaeoniaSpacing.space16), alignment: .trailing)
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
    let isLoading: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous)

        return configuration.label
            .font(PaeoniaTypography.button)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PaeoniaSpacing.space16)
            .padding(.vertical, PaeoniaSpacing.space12)
            .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.buttonHeight)
            .foregroundStyle(.paeoniaTextPrimary)
            .opacity(isLoading ? 0 : 1)
            .overlay {
                if isLoading {
                    ProgressView()
                        .tint(.paeoniaTextPrimary)
                        .accessibilityHidden(true)
                }
            }
            .background(Color.paeoniaSurfacePrimary, in: shape)
            .overlay {
                shape.strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault)
            }
            .opacity(configuration.isPressed ? 0.85 : 1)
            .opacity(isEnabled || isLoading ? 1 : 0.5)
            .contentShape(shape)
            .scaleEffect(configuration.isPressed && !isLoading && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : PaeoniaMotion.buttonPress, value: configuration.isPressed)
            .allowsHitTesting(!isLoading)
            .accessibilityValue(isLoading ? Text(.commonLoading) : Text(verbatim: ""))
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
