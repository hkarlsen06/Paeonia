import Observation
import UIKit

/// A step between profile setup and the paywall for the person who starts the couple.
/// The order here is the order they play in.
nonisolated enum InviterSetupStep: String, Codable, CaseIterable, Sendable {
    /// Add the widget, which shows the first drawing made before sign-in.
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

/// Runs the steps before the paywall for someone who signed in to start a couple: add
/// the widget with their first drawing on it, then answer the first question. The
/// partner unwraps both when they join. A step that doesn't apply is passed over: the
/// widget is on the Home Screen already or there is no drawing, or the question is
/// answered. The widget can wait until later, and the question can't. When none is
/// left, the welcome flow marks the steps finished and the root moves on to the paywall
/// or the invite screen.
@Observable
final class InviterSetupModel {
    enum Screen: Equatable {
        case widget
        case question
    }

    private(set) var screen: Screen?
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
    @ObservationIgnored private var queue: [InviterSetupStep] = []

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
    /// The same person again does nothing.
    func start(ownerUserID: String, firstDay: InviterFirstDayModel, welcomeFlow: WelcomeFlowModel) async {
        guard ownerUserID != self.ownerUserID else {
            return
        }
        self.ownerUserID = ownerUserID
        self.firstDay = firstDay
        self.welcomeFlow = welcomeFlow
        screen = nil
        shownStepCount = 0
        drawing = nil

        let finished = welcomeFlow.inviterSetup?.finishedSteps ?? []
        Task { await firstDay.loadQuestion() }
        if !finished.contains(.widget),
           !(await WidgetNudgeModel.isWidgetInstalled(configurations: widgetConfigurations)) {
            drawing = if let loadDrawing { await loadDrawing() } else { await welcomeFlow.firstDrawingImage() }
        }
        await waitForQuestion()
        guard ownerUserID == self.ownerUserID else {
            return
        }
        queue = InviterSetupStep.allCases.filter { step in
            guard !finished.contains(step) else {
                return false
            }
            return switch step {
            case .widget: drawing != nil
            case .question: !firstDay.hasAnsweredQuestion
            }
        }
        stepCount = queue.count
        advance()
    }

    /// Awaiting the load would outlast the timeout, so this checks the model's flag.
    private func waitForQuestion() async {
        let deadline = ContinuousClock.now + loadTimeout
        while firstDay?.hasLoaded != true, !Task.isCancelled, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func widgetFinished() {
        welcomeFlow?.finishInviterSetupStep(.widget)
        drawing = nil
        advance()
    }

    func questionFinished() {
        welcomeFlow?.finishInviterSetupStep(.question)
        advance()
    }

    private func advance() {
        guard !queue.isEmpty else {
            welcomeFlow?.finishInviterSetup()
            return
        }
        screen = switch queue.removeFirst() {
        case .widget: .widget
        case .question: .question
        }
        shownStepCount += 1
    }

    /// Where the steps are for the onboarding progress bar. The steps shown before the
    /// one on screen count as finished.
    var onboardingStage: OnboardingStage {
        .inviterSetup(finished: max(shownStepCount - 1, 0), total: max(stepCount, 1))
    }
}
