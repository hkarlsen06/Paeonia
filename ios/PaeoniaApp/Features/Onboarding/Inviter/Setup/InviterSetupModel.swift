import Observation
import UIKit

/// A step between profile setup and the paywall for a new account without a partner.
/// The order here is the order they play in.
nonisolated enum InviterSetupStep: String, Codable, CaseIterable, Sendable {
    /// Make the first drawing, for someone who signed in without one, such as through
    /// "I already have an account".
    case drawing
    /// Add the widget, which shows the first drawing.
    case widget
    /// Answer the couple's first question.
    case question
}

/// How far one account got through the steps before the paywall, saved on this phone by
/// the welcome flow (`WelcomeFlowStoring.inviterSetup`), so an app kill resumes where it
/// stopped.
nonisolated struct InviterSetupProgress: Codable, Equatable, Sendable {
    let ownerUserID: String
    var finishedSteps: Set<InviterSetupStep> = []
    /// The steps are over and never show again for this account.
    var isFinished = false
}

/// Runs the steps before the paywall for a new account without a partner: make the
/// first drawing, add the widget with it on, then answer the first question. The
/// partner unwraps the drawing and the answer when they join. A step that doesn't apply
/// is passed over: a first drawing already waits (someone who made it before sign-in),
/// the widget is on the Home Screen already or its drawing doesn't load, or the question
/// is answered. The widget can wait until later, and the drawing and the question can't.
/// When none is left, the welcome flow marks the steps finished and the root moves on to
/// the paywall or the invite screen.
@Observable
final class InviterSetupModel {
    private(set) var screen: InviterSetupStep?
    /// The drawing screen, for the drawing step.
    private(set) var drawingViewModel: WidgetDrawingViewModel?
    /// The first drawing as the widget shows it, for the widget step.
    private(set) var drawing: UIImage?
    /// The first question, loaded as the steps start.
    private(set) var firstDay: InviterFirstDayModel?
    /// Steps shown so far, the one on screen included.
    private(set) var shownStepCount = 0
    /// Steps shown so far plus the steps still to come.
    private(set) var stepCount = 0

    /// Keeps the progress. Set by `start`.
    @ObservationIgnored private var welcomeFlow: WelcomeFlowModel?
    @ObservationIgnored private let widgetConfigurations: any WidgetConfigurationProviding
    /// Nil reads the drawing from the welcome flow.
    @ObservationIgnored private let loadDrawing: (@MainActor () async -> UIImage?)?
    @ObservationIgnored private let loadTimeout: Duration
    @ObservationIgnored private var ownerUserID: String?
    @ObservationIgnored private var authorName: String?
    @ObservationIgnored private var queue: [InviterSetupStep] = []
    /// A finished step is moving on, which can wait for the widget's drawing.
    @ObservationIgnored private var isAdvancing = false

    init(
        widgetConfigurations: any WidgetConfigurationProviding = WidgetCenterConfigurations(),
        loadDrawing: (@MainActor () async -> UIImage?)? = nil,
        loadTimeout: Duration = .seconds(2)
    ) {
        self.widgetConfigurations = widgetConfigurations
        self.loadDrawing = loadDrawing
        self.loadTimeout = loadTimeout
    }

    /// Decides the steps for `ownerUserID` from `welcomeFlow`'s progress and shows the
    /// first one, or finishes when none apply. Waits up to `loadTimeout` for the question.
    /// One that has not loaded by then still gets its step, and opening it tries again.
    /// The same person again does nothing, until `reset`. A start cancelled before the
    /// steps are decided forgets the person, so the next start runs in full.
    func start(
        ownerUserID: String,
        authorName: String?,
        firstDay: InviterFirstDayModel,
        welcomeFlow: WelcomeFlowModel
    ) async {
        guard ownerUserID != self.ownerUserID else {
            return
        }
        reset()
        self.ownerUserID = ownerUserID
        self.authorName = authorName
        self.firstDay = firstDay
        self.welcomeFlow = welcomeFlow

        let finished = welcomeFlow.inviterSetup?.finishedSteps ?? []
        Task { await firstDay.loadQuestion() }
        let isWidgetInstalled = if finished.contains(.widget) {
            false
        } else {
            await WidgetNudgeModel.isWidgetInstalled(configurations: widgetConfigurations)
        }
        guard isCurrent(ownerUserID) else {
            return
        }
        await waitForQuestion()
        guard isCurrent(ownerUserID) else {
            return
        }
        queue = InviterSetupStep.allCases.filter { step in
            guard !finished.contains(step) else {
                return false
            }
            return switch step {
            case .drawing: !welcomeFlow.hasWaitingDrawing
            case .widget: !isWidgetInstalled
            case .question: !firstDay.hasAnsweredQuestion
            }
        }
        stepCount = queue.count
        await advance()
    }

    /// Forgets the steps, for when the session ends. The same person can then start over.
    func reset() {
        screen = nil
        drawingViewModel = nil
        drawing = nil
        firstDay = nil
        shownStepCount = 0
        stepCount = 0
        welcomeFlow = nil
        ownerUserID = nil
        authorName = nil
        queue = []
        isAdvancing = false
    }

    /// Still starting for `ownerUserID`. A cancelled start forgets the person.
    private func isCurrent(_ ownerUserID: String?) -> Bool {
        guard let ownerUserID, ownerUserID == self.ownerUserID else {
            return false
        }
        if Task.isCancelled {
            reset()
            return false
        }
        return true
    }

    /// Awaiting the load would outlast the timeout, so this checks the model's flag.
    private func waitForQuestion() async {
        let deadline = ContinuousClock.now + loadTimeout
        while firstDay?.hasLoaded != true, !Task.isCancelled, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The step on screen is done. Saved, so it never shows again for this account.
    func finish(_ step: InviterSetupStep) async {
        guard screen == step, !isAdvancing else {
            return
        }
        isAdvancing = true
        welcomeFlow?.finishInviterSetupStep(step)
        await advance()
        isAdvancing = false
    }

    /// Shows the next step. The widget step loads its drawing first and is passed over
    /// when there is none.
    private func advance() async {
        let owner = ownerUserID
        while !queue.isEmpty {
            let next = queue.removeFirst()
            switch next {
            case .drawing:
                guard let owner, let userID = UUID(uuidString: owner) else {
                    stepCount -= 1
                    continue
                }
                drawingViewModel = welcomeFlow?.setupDrawingViewModel(ownerUserID: userID, authorName: authorName)
            case .widget:
                let image = if let loadDrawing { await loadDrawing() } else { await welcomeFlow?.firstDrawingImage() }
                guard isCurrent(owner) else {
                    return
                }
                guard let image else {
                    stepCount -= 1
                    continue
                }
                drawing = image
            case .question:
                break
            }
            show(next)
            return
        }
        welcomeFlow?.finishInviterSetup()
    }

    /// The step before keeps its content until `start` or `reset`, so it can fade out.
    private func show(_ step: InviterSetupStep) {
        screen = step
        shownStepCount += 1
    }

    /// Where the steps are for the onboarding progress bar. The steps shown before the
    /// one on screen count as finished.
    var onboardingStage: OnboardingStage {
        .inviterSetup(finished: max(shownStepCount - 1, 0), total: max(stepCount, 1))
    }
}
