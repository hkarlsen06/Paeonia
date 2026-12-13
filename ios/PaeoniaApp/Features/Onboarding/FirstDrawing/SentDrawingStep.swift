import SwiftUI
import UIKit

/// The landed stage's look, built from the step's `SentDrawing` and purpose.
private struct SentDrawingLanding {
    let arrival: DrawingArrival
    let title: LocalizedStringResource
    /// The how-to follows Continue. Its room is kept, unseen, so the picture stays where
    /// it is when the how-to comes in.
    let leadsToNudge: Bool
    let identifier: String
    let onContinue: () -> Void
}

/// A sent first drawing on the picture of a Home Screen (`SentDrawing`). While landed,
/// the picture fades in once `arrival` is `.settling`, with `purpose`'s title and
/// Continue, so the picture the drawing flies to holds still. The how-to's room is
/// kept, unseen, when it follows. At the how-to it looks for the widget when it appears
/// and each time the app comes back to the front. Once it finds it, the step celebrates
/// and offers Continue. Before that the only choice is the quiet Later, which waits
/// until the person has left the app once, the how-to has played through, or they
/// tapped the screen a few times, so the first thing they see is how to add it, not a
/// way past it. Later is available immediately for a stationary demo or someone
/// using assistive controls. The owner moves the same
/// view from the landing to the how-to, so the picture stays. To skip the step for
/// someone who already has the widget, check `WidgetNudgeModel.isWidgetInstalled()`
/// first.
struct SentDrawingStep: View {
    let sent: SentDrawing
    let purpose: FirstDrawingPurpose
    let arrival: DrawingArrival
    let authorName: String?
    let placement: OnboardingStepPlacement
    let onLandedContinue: () -> Void
    /// Later, or Continue once the widget was found.
    let onFinish: () -> Void

    @State private var model: WidgetNudgeModel
    /// Fixed for the step's life, so the art keeps its place when the landing ends.
    @State private var opensWithLanding: Bool
    @State private var activeStep = 0
    @State private var bloomStart: Date?
    @State private var hasFinished = false
    @State private var offersLater = false
    @State private var screenTaps = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityPresentation(.controls) private var showsControls

    private static let stepInterval: Duration = .seconds(2.4)
    /// Taps on the how-to that bring Later in early, for someone tapping to get past it.
    private static let tapsThatOfferLater = 3

    init(
        sent: SentDrawing,
        purpose: FirstDrawingPurpose,
        arrival: DrawingArrival,
        authorName: String?,
        placement: OnboardingStepPlacement = .screenFrame,
        model: WidgetNudgeModel = WidgetNudgeModel(),
        onLandedContinue: @escaping () -> Void,
        onFinish: @escaping () -> Void
    ) {
        self.sent = sent
        self.purpose = purpose
        self.arrival = arrival
        self.authorName = authorName
        self.placement = placement
        self.onLandedContinue = onLandedContinue
        self.onFinish = onFinish
        _model = State(initialValue: model)
        _opensWithLanding = State(initialValue: sent.stage != .widgetNudge)
    }

    /// Set while the drawing is landed, nil once the how-to shows.
    private var landing: SentDrawingLanding? {
        guard case let .landed(next) = sent.stage else {
            return nil
        }
        return SentDrawingLanding(
            arrival: arrival,
            title: purpose.landedTitle,
            leadsToNudge: next == .widgetNudge,
            identifier: purpose.landedContinueIdentifier,
            onContinue: onLandedContinue
        )
    }

    /// The nudge runs once the landing is over.
    private var isNudging: Bool {
        landing == nil
    }

    /// The how-to plays on a loop until the widget is found. Reduce Motion keeps it still.
    private var playsSteps: Bool {
        !reduceMotion && !model.isAdded && isNudging && scenePhase == .active
    }

    private var showsHowTo: Bool {
        landing?.leadsToNudge ?? !model.isAdded
    }

    private struct CheckKey: Equatable {
        let scenePhase: ScenePhase
        let isNudging: Bool
    }

    var body: some View {
        OnboardingStepScaffold(
            title: title,
            message: landing == nil && model.isAdded ? .onboardingWidgetNudgeAddedMessage : nil,
            placement: placement,
            primary: primaryAction,
            secondary: model.isAdded || !offersLater || !isNudging
                ? nil
                : OnboardingStepAction(title: .onboardingWidgetNudgeLaterButton) { finish(added: false) },
            isReady: landing.map { $0.arrival >= .settling } ?? true,
            artEnters: !opensWithLanding
        ) {
            WidgetHomeScreenMock(
                drawing: sent.image,
                authorName: authorName,
                activeStep: playsSteps ? activeStep : nil,
                isAdded: model.isAdded,
                arrival: landing?.arrival ?? .landed
            )
            .frame(maxWidth: 230)
            .overlay {
                if let bloomStart, !reduceMotion {
                    GamePetalBloom(start: bloomStart, seed: "onboarding.widgetAdded", origin: UnitPoint(x: 0.5, y: 0.4))
                        .padding(-PaeoniaSpacing.space40)
                }
            }
        } content: {
            if showsHowTo {
                WidgetNudgeHowTo(activeStep: playsSteps ? activeStep : nil)
                    .opacity(isNudging ? 1 : 0)
                    .accessibilityHidden(true, isEnabled: !isNudging)
                    .transition(.opacity)
            }
        }
        .contentShape(.rect)
        .simultaneousGesture(TapGesture().onEnded { tappedScreen() }, isEnabled: isNudging && !offersLater)
        .animation(PaeoniaMotion.meaningfulMoment, value: model.isAdded)
        .animation(PaeoniaMotion.meaningfulMoment, value: isNudging)
        // Runs on appear and again each time the app comes back, since adding the
        // widget means leaving the app.
        .task(id: CheckKey(scenePhase: scenePhase, isNudging: isNudging)) {
            guard scenePhase == .active, isNudging else {
                return
            }
            let found = await model.checkAfterReturning()
            guard found, !Task.isCancelled else {
                return
            }
            celebrate()
        }
        .task(id: playsSteps) {
            await playSteps()
        }
        .onChange(of: isNudging && (reduceMotion || showsControls), initial: true) { _, immediate in
            if immediate { offersLater = true }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                offersLater = true
            }
        }
    }

    private var title: LocalizedStringResource {
        if let landing {
            return landing.title
        }
        return model.isAdded ? .onboardingWidgetNudgeAddedTitle : .onboardingWidgetNudgeTitle
    }

    private var primaryAction: OnboardingStepAction? {
        if let landing {
            return OnboardingStepAction(
                title: .onboardingWidgetNudgeContinueButton,
                identifier: landing.identifier,
                action: landing.onContinue
            )
        }
        return model.isAdded
            ? OnboardingStepAction(title: .onboardingWidgetNudgeContinueButton) { finish(added: true) }
            : nil
    }

    private func playSteps() async {
        guard playsSteps else {
            return
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.stepInterval)
            guard !Task.isCancelled else {
                return
            }
            activeStep = (activeStep + 1) % WidgetNudgeHowTo.stepCount
            if activeStep == 0 { offersLater = true }
        }
    }

    private func tappedScreen() {
        screenTaps += 1
        if screenTaps >= Self.tapsThatOfferLater {
            offersLater = true
        }
    }

    private func celebrate() {
        guard !hasFinished else {
            return
        }
        PaeoniaHaptics.widgetAdded()
        GameSound.win.play(in: .app)
        if !reduceMotion {
            bloomStart = Date()
        }
        AccessibilityNotification.Announcement(
            String(localized: .onboardingWidgetNudgeAddedTitle)
        ).post()
    }

    private func finish(added: Bool) {
        guard !hasFinished else {
            return
        }
        hasFinished = true
        if added {
            PaeoniaHaptics.celebrationContinued()
        }
        onFinish()
    }
}

#if DEBUG
/// Says the widget is there after a few seconds, so the preview shows the success beat.
nonisolated private struct PreviewWidgetConfigurations: WidgetConfigurationProviding {
    let addedAt = Date().addingTimeInterval(6)

    // swiftlint:disable:next async_without_await
    func installedWidgetKinds() async throws -> [String] {
        Date() > addedAt ? [PaeoniaAppGroup.widgetKind] : []
    }
}

#Preview("Waiting, then added") {
    SentDrawingStep(
        sent: .widgetNudge(UIImage(resource: .placeholderSketch)),
        purpose: .waitsForPartner,
        arrival: .landed,
        authorName: "Hjalmar",
        placement: .standalone,
        model: WidgetNudgeModel(configurations: PreviewWidgetConfigurations(), recheckDelay: .seconds(7)),
        onLandedContinue: {},
        onFinish: {}
    )
    .preferredColorScheme(.dark)
}

#Preview("In the screen frame") {
    PaeoniaScreenFrame {
        SentDrawingStep(
            sent: .widgetNudge(UIImage(resource: .placeholderSketch)),
            purpose: .waitsForPartner,
            arrival: .landed,
            authorName: "Elena",
            onLandedContinue: {},
            onFinish: {}
        )
    }
    .preferredColorScheme(.dark)
}
#endif
