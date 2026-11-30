import SwiftUI
import UIKit

/// A sent drawing landing on the picture of the Home Screen before the nudge starts. The
/// picture fades in once `arrival` is `.settling`, and the title and Continue come with
/// it, so the picture the drawing flies to holds still.
struct WidgetNudgeLanding {
    let arrival: DrawingArrival
    let title: LocalizedStringResource
    /// The how-to follows Continue. Its room is kept, unseen, so the picture stays where
    /// it is when the how-to comes in.
    let leadsToNudge: Bool
    let onContinue: () -> Void
}

/// Shown right after the person drew their first drawing. It shows the drawing on a
/// picture of the Home Screen widget and walks them through adding the real one.
///
/// The step looks for the widget when it appears and each time the app comes back to
/// the front. Once it finds it, the step celebrates and offers Continue. Before that
/// the only choice is the quiet Later, which waits until the person has left the app
/// once or the how-to has played through, so the first thing they see is how to add
/// it, not a way past it. `onFinish` gets whether the
/// widget was added. With a `landing`, the step opens on the drawing landing, and the
/// parent turns `landing` to nil on the same view to start the nudge, so the picture
/// stays. To skip the step for someone who already has the widget, check
/// `WidgetNudgeModel.isWidgetInstalled()` first.
struct WidgetNudgeStep: View {
    let drawing: UIImage
    let authorName: String?
    let placement: OnboardingStepPlacement
    let landing: WidgetNudgeLanding?
    let onFinish: (_ added: Bool) -> Void

    @State private var model: WidgetNudgeModel
    /// Fixed for the step's life, so the art keeps its place when the landing ends.
    @State private var opensWithLanding: Bool
    @State private var activeStep = 0
    @State private var bloomStart: Date?
    @State private var hasFinished = false
    @State private var offersLater = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let stepInterval: Duration = .seconds(2.4)

    init(
        drawing: UIImage,
        authorName: String? = nil,
        placement: OnboardingStepPlacement = .screenFrame,
        landing: WidgetNudgeLanding? = nil,
        model: WidgetNudgeModel = WidgetNudgeModel(),
        onFinish: @escaping (_ added: Bool) -> Void
    ) {
        self.drawing = drawing
        self.authorName = authorName
        self.placement = placement
        self.landing = landing
        self.onFinish = onFinish
        _model = State(initialValue: model)
        _opensWithLanding = State(initialValue: landing != nil)
    }

    /// The nudge runs once the landing is over.
    private var isNudging: Bool {
        landing == nil
    }

    /// The how-to plays on a loop until the widget is found. Reduce Motion keeps it still.
    private var playsSteps: Bool {
        !reduceMotion && !model.isAdded && isNudging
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
                drawing: drawing,
                authorName: authorName,
                activeStep: playsSteps ? activeStep : nil,
                isAdded: model.isAdded,
                hidesWidget: (landing?.arrival ?? .landed) < .landed
            )
            .frame(maxWidth: 230)
            .fadesInWithTheLanding(landing?.arrival ?? .landed)
            .overlay {
                if let bloomStart {
                    GamePetalBloom(start: bloomStart, seed: "onboarding.widgetAdded", origin: UnitPoint(x: 0.5, y: 0.4))
                        .padding(-PaeoniaSpacing.space40)
                }
            }
        } content: {
            if showsHowTo {
                WidgetNudgeHowTo(activeStep: playsSteps ? activeStep : nil)
                    .opacity(isNudging ? 1 : 0)
                    .accessibilityHidden(!isNudging)
                    .transition(.opacity)
            }
        }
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
        .task(id: isNudging) {
            guard isNudging else {
                return
            }
            try? await Task.sleep(for: Self.stepInterval * WidgetNudgeHowTo.stepCount)
            offersLater = true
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
                identifier: "postPairing.landed.continue",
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
        onFinish(added)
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
    WidgetNudgeStep(
        drawing: UIImage(resource: .placeholderSketch),
        authorName: "Hjalmar",
        placement: .standalone,
        model: WidgetNudgeModel(configurations: PreviewWidgetConfigurations(), recheckDelay: .seconds(7)),
        onFinish: { _ in }
    )
    .preferredColorScheme(.dark)
}

#Preview("In the screen frame") {
    PaeoniaScreenFrame {
        WidgetNudgeStep(
            drawing: UIImage(resource: .placeholderSketch),
            authorName: "Elena",
            onFinish: { _ in }
        )
    }
    .preferredColorScheme(.dark)
}
#endif
