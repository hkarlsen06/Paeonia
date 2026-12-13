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
/// first drawing, see it land on a Home Screen and add the widget with it on, then
/// answer the first question. The partner unwraps the drawing and the answer when they
/// join. A step that doesn't apply is passed over: a first drawing already waits
/// (someone who made it before sign-in), the widget is on the Home Screen already or its
/// drawing doesn't load, or the question is answered. The widget and first question
/// can wait until later. When no step is left, the welcome flow marks the
/// steps finished and the root moves on to the paywall or the invite screen.
///
/// The drawing and the widget are one `SentDrawing` screen after the send, so the Home
/// Screen stays while the how-to comes in around it. The widget's saved step is its
/// how-to.
@Observable
final class InviterSetupModel {
    enum Screen: Equatable {
        /// The drawing screen, over the root's frame. Nothing shows under it.
        case drawing
        /// The first drawing on the Home Screen picture: landed after a send, then the
        /// widget how-to on the same screen. A resume after the send opens at the how-to.
        case sentDrawing(SentDrawing)
        case question

        /// Steps known to follow this one, for the progress bar. The drawing is followed
        /// by its landing, which shows only after a send with a picture.
        fileprivate var stepsAfter: Int {
            switch self {
            case .drawing: 1
            case let .sentDrawing(sent): sent.stepsAfter
            case .question: 0
            }
        }
    }

    private(set) var screen: Screen?
    /// Built when the drawing step shows and kept until `reset`, so the canvas can fade
    /// out after the send.
    private(set) var drawingViewModel: WidgetDrawingViewModel?
    /// The sent drawing's flight from the canvas over the root's frame into the Home
    /// Screen picture in it.
    let flight = DrawingFlight()
    /// The first question, loaded as the steps start.
    private(set) var firstDay: InviterFirstDayModel?
    /// Steps shown so far, the one on screen included.
    private(set) var shownStepCount = 0
    /// Persisted steps still to come. Observed, because the step count derives from it.
    private var queue: [InviterSetupStep] = []

    var isCanvasOpen: Bool { screen == .drawing }

    /// Steps shown so far plus the steps still to come.
    var stepCount: Int { shownStepCount + (screen?.stepsAfter ?? 0) + queue.count }

    /// Keeps the progress. Set by `start`.
    @ObservationIgnored private var welcomeFlow: WelcomeFlowModel?
    @ObservationIgnored private let widgetConfigurations: any WidgetConfigurationProviding
    /// Nil reads the drawing from the welcome flow.
    @ObservationIgnored private let loadDrawing: (@MainActor () async -> UIImage?)?
    @ObservationIgnored private let loadTimeout: Duration
    @ObservationIgnored private var ownerUserID: String?
    @ObservationIgnored private var authorName: String?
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
        await advance()
    }

    /// Forgets the steps, for when the session ends. The same person can then start over.
    func reset() {
        screen = nil
        drawingViewModel = nil
        flight.reset()
        firstDay = nil
        shownStepCount = 0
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

    /// The drawing went out. `.drawing` is saved as finished first, so an app kill after
    /// the send never asks to draw again. With a picture, the landing shows on the screen
    /// the widget step then uses when it is due (its `.widget` leaves the queue). With
    /// none, the next step comes. Does nothing off the drawing screen, so a second send
    /// leaves the landing as it is. The picture path changes `screen` before its first
    /// suspension.
    func drawingSent(_ picture: UIImage?) async {
        guard screen == .drawing, !isAdvancing else {
            return
        }
        welcomeFlow?.finishInviterSetupStep(.drawing)
        guard let picture else {
            await moveOn()
            return
        }
        let nudgeFollows = queue.first == .widget
        if nudgeFollows {
            queue.removeFirst()
        }
        show(.sentDrawing(.landed(picture, nudgeFollows: nudgeFollows)))
    }

    /// Continue on the landed drawing: the how-to on the same screen, or the next step.
    func landedContinued() async {
        guard case let .sentDrawing(sent) = screen, !isAdvancing else {
            return
        }
        switch sent.continuation {
        case nil:
            return
        case .moveOn:
            await moveOn()
        case let .nudge(next):
            show(.sentDrawing(next))
        }
    }

    /// Later, or Continue once the widget was found. Saves `.widget` as finished.
    func widgetNudgeFinished() async {
        guard case let .sentDrawing(sent) = screen, sent.stage == .widgetNudge, !isAdvancing else {
            return
        }
        welcomeFlow?.finishInviterSetupStep(.widget)
        await moveOn()
    }

    /// The answer is saved or deferred. The invite screen still offers an unfinished question.
    func questionStepFinished() async {
        guard screen == .question, !isAdvancing else {
            return
        }
        welcomeFlow?.finishInviterSetupStep(.question)
        await moveOn()
    }

    /// Moving on can wait for the widget's drawing, so a second call meanwhile does nothing.
    private func moveOn() async {
        isAdvancing = true
        await advance()
        isAdvancing = false
    }

    /// Shows the next queued step. The widget step loads its drawing first and is passed
    /// over when there is none.
    private func advance() async {
        let owner = ownerUserID
        while !queue.isEmpty {
            let next = queue.removeFirst()
            switch next {
            case .drawing:
                guard let owner, let userID = UUID(uuidString: owner) else {
                    continue
                }
                drawingViewModel = welcomeFlow?.setupDrawingViewModel(ownerUserID: userID, authorName: authorName)
                show(.drawing)
            case .widget:
                let image = if let loadDrawing { await loadDrawing() } else { await welcomeFlow?.firstDrawingImage() }
                guard isCurrent(owner) else {
                    return
                }
                guard let image else {
                    continue
                }
                show(.sentDrawing(.widgetNudge(image)))
            case .question:
                show(.question)
            }
            return
        }
        welcomeFlow?.finishInviterSetup()
    }

    /// The step before keeps its content until `start` or `reset`, so it can fade out.
    private func show(_ next: Screen) {
        screen = next
        shownStepCount += 1
    }

    /// Where the steps are for the onboarding progress bar. The steps shown before the
    /// one on screen count as finished.
    var onboardingStage: OnboardingStage {
        .inviterSetup(finished: max(shownStepCount - 1, 0), total: max(stepCount, 1))
    }
}
