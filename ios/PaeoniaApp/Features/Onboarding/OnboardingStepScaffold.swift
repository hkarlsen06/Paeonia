import SwiftUI

/// Where an onboarding step is shown. Inside `PaeoniaScreenFrame` the frame already
/// draws the background, the side margins and the column width, so the step adds none
/// of them. After pairing the step stands alone and draws them itself.
enum OnboardingStepPlacement {
    case screenFrame
    case standalone
}

/// Keep the next action under the thumb, unless doing so could leave too little
/// space for the step. In that case the actions follow the content in the scroll.
struct OnboardingPage<Content: View, Actions: View>: View {
    var placement: OnboardingStepPlacement = .screenFrame
    /// Long steps with a field at the bottom keep the field and its action in one scroll.
    var inlineActions = false
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var scrollsActions: Bool {
        inlineActions || dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
    }

    var body: some View {
        PaeoniaScreenScroll {
            VStack(spacing: PaeoniaSpacing.sectionSpacing) {
                content
                if scrollsActions {
                    actions
                }
            }
            .frame(maxWidth: .infinity)
            // On the content, so the scroll view is as wide as the screen. It clips at its
            // edges, which cut the glow around a gift short of the screen's.
            .modifier(OnboardingStepColumn(placement: placement))
        }
        .paeoniaBottomBar(spacing: 0) {
            if !scrollsActions {
                actions
                    .padding(.top, PaeoniaSpacing.space12)
                    .padding(.bottom, placement == .standalone ? PaeoniaSpacing.space16 : 0)
                    .modifier(OnboardingStepColumn(placement: placement))
                    .onboardingBottomBarFade()
            }
        }
        .background {
            if placement == .standalone {
                PaeoniaGlowBackground()
            }
        }
    }
}

/// A button in an onboarding step's bottom bar.
struct OnboardingStepAction {
    let title: LocalizedStringResource
    /// Shows a spinner in place of the title and ignores taps.
    var isLoading = false
    var isEnabled = true
    /// Lets a UI test find the button.
    var identifier: String?
    let action: () -> Void
}

/// The shared layout of an onboarding step: optional art at the top, a title and a
/// short message, the step's own content, and a bottom bar with a primary button and
/// a quiet second choice under it. Everything drops in with the screen entrance
/// cascade (art, text, content, then the bar). Either button can come and go, for a
/// step whose choices change, and the bar animates the change. A step shorter than
/// the screen sits a little above the middle of the space above the bar.
struct OnboardingStepScaffold<Art: View, Content: View>: View {
    let title: LocalizedStringResource
    let message: LocalizedStringResource?
    let messageColor: Color
    let placement: OnboardingStepPlacement
    let primary: OnboardingStepAction?
    let secondary: OnboardingStepAction?
    let inlineActions: Bool
    /// Holds the entrance until the step has what it needs to show. Once true, it
    /// must stay true.
    let isReady: Bool
    /// The id of a view in the content to scroll into sight, such as a picker that
    /// just opened under the fold. The scroll runs each time it changes to a new id.
    let scrollTarget: AnyHashable?
    /// False leaves the art out of the entrance cascade, for art that something flies
    /// into and so must not move. The step then fades the art in itself.
    let artEnters: Bool
    private let art: Art
    private let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        title: LocalizedStringResource,
        message: LocalizedStringResource? = nil,
        messageColor: Color = .paeoniaTextSecondary,
        placement: OnboardingStepPlacement = .screenFrame,
        primary: OnboardingStepAction? = nil,
        secondary: OnboardingStepAction? = nil,
        inlineActions: Bool = false,
        isReady: Bool = true,
        scrollTarget: AnyHashable? = nil,
        artEnters: Bool = true,
        @ViewBuilder art: () -> Art,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.message = message
        self.messageColor = messageColor
        self.placement = placement
        self.primary = primary
        self.secondary = secondary
        self.inlineActions = inlineActions
        self.isReady = isReady
        self.scrollTarget = scrollTarget
        self.artEnters = artEnters
        self.art = art()
        self.content = content()
    }

    var body: some View {
        ScrollViewReader { proxy in
            scrollView
                .onChange(of: scrollTarget) { _, target in
                    guard let target else {
                        return
                    }
                    withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
                        proxy.scrollTo(target, anchor: .bottom)
                    }
                }
        }
    }

    private var scrollView: some View {
        OnboardingPage(placement: placement, inlineActions: inlineActions) {
            if Art.self != EmptyView.self {
                if artEnters {
                    art
                        .launchEntrance(order: 1)
                } else {
                    art
                }
            }

            header
                .launchEntrance(order: 2)

            content
                .launchEntrance(order: 3)
        } actions: {
            actionBar
                .launchEntrance(order: 4)
        }
        .screenEntranceGroup(isReady: isReady)
    }

    private var header: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(title)
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .contentTransition(.opacity)
                .accessibilityAddTraits(.isHeader)

            if let message {
                Text(message)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(messageColor)
                    .contentTransition(.opacity)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }

    private var actionBar: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            if let primary {
                Button(action: primary.action) {
                    Text(primary.title)
                        .monospacedDigit()
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: primary.isLoading))
                // Off while the bar is still invisible, so no tap or VoiceOver action lands unseen.
                .disabled(!primary.isEnabled || primary.isLoading || !isReady)
                .accessibilityIdentifier(primary.identifier ?? "")
                .transition(buttonTransition)
            }

            if let secondary {
                Button(action: secondary.action) {
                    Text(secondary.title)
                }
                .buttonStyle(PaeoniaQuietButtonStyle(isLoading: secondary.isLoading))
                .disabled(!secondary.isEnabled || secondary.isLoading || !isReady)
                .accessibilityIdentifier(secondary.identifier ?? "")
                .frame(maxWidth: .infinity)
                .transition(buttonTransition)
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: primary == nil)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: secondary == nil)
    }

    private var buttonTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12))
    }
}

extension OnboardingStepScaffold where Art == EmptyView {
    init(
        title: LocalizedStringResource,
        message: LocalizedStringResource? = nil,
        placement: OnboardingStepPlacement = .screenFrame,
        primary: OnboardingStepAction? = nil,
        secondary: OnboardingStepAction? = nil,
        inlineActions: Bool = false,
        isReady: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            message: message,
            placement: placement,
            primary: primary,
            secondary: secondary,
            inlineActions: inlineActions,
            isReady: isReady,
            art: { EmptyView() },
            content: content
        )
    }
}

/// The margins and column width `PaeoniaScreenFrame` gives its content, for a step
/// that stands alone.
private struct OnboardingStepColumn: ViewModifier {
    let placement: OnboardingStepPlacement

    func body(content: Content) -> some View {
        switch placement {
        case .screenFrame:
            content
        case .standalone:
            content
                .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                .contentMargins(for: .container, edges: .horizontal)
        }
    }
}

#if DEBUG
#Preview("Standalone") {
    OnboardingStepScaffold(
        title: .onboardingQuestionTimeTitle,
        message: .onboardingQuestionTimeMessagePaired,
        placement: .standalone,
        primary: OnboardingStepAction(title: .onboardingWidgetNudgeContinueButton) {},
        secondary: OnboardingStepAction(title: .onboardingQuestionTimeNotNowButton) {}
    ) {
        Image(systemName: "sparkles")
            .font(.system(size: 44, weight: .semibold))
            .foregroundStyle(.paeoniaOrnament)
    } content: {
        Text(verbatim: "Step content")
            .foregroundStyle(.paeoniaTextSecondary)
    }
    .preferredColorScheme(.dark)
}

#Preview("In the screen frame") {
    PaeoniaScreenFrame {
        OnboardingStepScaffold(
            title: .onboardingWidgetNudgeTitle,
            secondary: OnboardingStepAction(title: .onboardingWidgetNudgeLaterButton) {}
        ) {
            Text(verbatim: "Step content")
                .foregroundStyle(.paeoniaTextSecondary)
        }
    }
    .preferredColorScheme(.dark)
}
#endif
