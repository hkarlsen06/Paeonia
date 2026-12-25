#if DEBUG
  import SwiftUI

  /// The inviter's path before their partner joins: the start date and drawing steps
  /// before sign-in, the drawing, widget and first question steps before the paywall,
  /// and the invite screen with the first question answered. `Pairing invite · ready` shows it
  /// unanswered. The rest of the path runs in `Local flow · fresh install` and
  /// `Local flow · onboarding`.
  nonisolated extension DeveloperScenario {
    static let inviter: [DeveloperScenario] = [
      welcomeStartDate, welcomeDrawing, inviterSetupDrawing, inviterSetupWidget, inviterSetupQuestion,
      pairingInviteFirstDayDone,
      pairingInviteFirstDrawing,
    ]

    static let welcomeStartDate = DeveloperScenario(
      "welcome-start-date", "Welcome · start date",
      "When did you get together, then the days count-up", .launchAndAuth
    ) { _ in DeveloperStartDateScenarioView() }
    static let welcomeDrawing = DeveloperScenario(
      "welcome-drawing", "Welcome · first drawing",
      "The first drawing before sign-in; wait two seconds for the dotted face", .launchAndAuth
    ) { _ in DeveloperWelcomeScenarioView(entry: .drawing) }
    static let inviterSetupDrawing = DeveloperScenario(
      "inviter-setup-drawing", "Before the paywall · first drawing",
      "Signed in without a drawing: draw, add the widget, then answer", .pairing
    ) { _ in DeveloperInviterSetupScenarioView(finished: []) }
    static let inviterSetupWidget = DeveloperScenario(
      "inviter-setup-widget", "Before the paywall · widget",
      "Add the widget with the first drawing on it", .pairing
    ) { _ in DeveloperInviterSetupScenarioView(finished: [.drawing]) }
    static let inviterSetupQuestion = DeveloperScenario(
      "inviter-setup-question", "Before the paywall · first question",
      "Answer the first question, then the paywall", .pairing
    ) { _ in DeveloperInviterSetupScenarioView(finished: [.drawing, .widget]) }
    static let pairingInviteFirstDayDone = DeveloperScenario(
      "pairing-invite-first-day-done", "Pairing invite · first question answered",
      "First answer saved", .pairing
    ) { _ in DeveloperInviterScenarioView() }
    static let pairingInviteFirstDrawing = DeveloperScenario(
      "pairing-invite-first-drawing", "Pairing invite · first drawing made",
      "The first drawing is saved, so the share text names a gift", .pairing
    ) { _ in DeveloperInviterScenarioView(answered: false, drawing: true) }
  }

  /// The start date step on its own. Continue plays the count-up, and the step stays.
  private struct DeveloperStartDateScenarioView: View {
    var body: some View {
      PaeoniaScreenFrame {
        WelcomeStartDateStep(savedDate: nil, onBack: {}, onSave: { _ in }, onSkip: {}, onFinish: {})
      }
    }
  }

  /// The steps before the paywall with a local canvas and first day draft. The drawing
  /// step's canvas fills the screen over the frame, as in the app. The widget step shows
  /// the drawing made in the drawing step, or a sample when the scenario starts after it.
  /// The steps start over once they finish.
  private struct DeveloperInviterSetupScenarioView: View {
    let finished: Set<InviterSetupStep>

    @State private var model: InviterSetupModel
    @State private var welcomeFlow: WelcomeFlowModel?
    @State private var run = 0

    private var ownerUserID: String { DeveloperScenarioFixture.currentUserID.uuidString }

    init(finished: Set<InviterSetupStep>) {
      self.finished = finished
      var sampleDrawing: (@MainActor () async -> UIImage?)?
      if finished.contains(.drawing) {
        sampleDrawing = { UIImage(resource: .placeholderSketch) }
      }
      _model = State(
        initialValue: InviterSetupModel(widgetConfigurations: DeveloperInviterNoWidgets(), loadDrawing: sampleDrawing)
      )
    }

    var body: some View {
      InviterSetupDrawingStage(model: model) {
        PaeoniaScreenFrame(progress: progress) { steps }
      }
    }

    @ViewBuilder
    private var steps: some View {
      if let welcomeFlow, welcomeFlow.inviterSetupIsDue(for: ownerUserID) {
        InviterSetupView(
          model: model,
          welcomeFlow: welcomeFlow,
          ownerUserID: ownerUserID,
          authorName: "Alex",
          firstDay: DeveloperInviterFixture.firstDayModel(answered: false),
          joinCodeSubmission: PairingCodeSubmission(accept: { _ in welcomeFlow.finishInviterSetup() })
        )
        .id(run)
      } else {
        Button { restart() } label: { Text(verbatim: "Start again") }
          .buttonStyle(PaeoniaSecondaryButtonStyle())
          .frame(maxHeight: .infinity)
          .task { if welcomeFlow == nil { restart() } }
      }
    }

    private var progress: Double? {
      OnboardingProgress.fraction(path: .starting, stage: model.onboardingStage)
    }

    private func restart() {
      let store = InMemoryWelcomeFlowStore()
      store.inviterSetup = InviterSetupProgress(ownerUserID: ownerUserID, finishedSteps: finished)
      let pendingUploads = WidgetPendingUploadStore(defaults: DeveloperInviterFixture.defaults)
      pendingUploads.clearAll()
      welcomeFlow = WelcomeFlowModel(
        store: store,
        widgetCanvas: DeveloperWidgetCanvasService(),
        widgetPendingUploads: pendingUploads
      )
      model.reset()
      run += 1
    }
  }

  private struct DeveloperInviterNoWidgets: WidgetConfigurationProviding {
    // swiftlint:disable:next async_without_await
    func installedWidgetKinds() async throws -> [String] { [] }
  }

  /// The invite screen with a local invite and a local first day draft.
  private struct DeveloperInviterScenarioView: View {
    var answered = true
    var drawing = false

    var body: some View {
      PaeoniaScreenFrame {
        PairingInviteView(
          session: DeveloperScenarioFixture.completeSession,
          viewModel: PairingInviteViewModel(
            userID: DeveloperScenarioFixture.currentUserID.uuidString,
            pairingService: DeveloperScenarioPairingService(mode: .ready),
            operationProvider: DeveloperScenarioOperationProvider(),
            inviteStore: DeveloperScenarioInviteStore(invite: nil),
            now: { DeveloperScenarioFixture.now }
          ),
          firstDayModel: DeveloperInviterFixture.firstDayModel(answered: answered, drawing: drawing),
          showsManageSubscription: true,
          joinCodeSubmission: PairingCodeSubmission(accept: { _ in }),
          onRefreshAccess: {},
          onSignOut: {},
          onDeleteAccount: {}
        )
      }
    }
  }

  enum DeveloperInviterFixture {
    /// Keeps the scenarios' "not sent yet" state and widget names out of the app's own.
    static let defaults = UserDefaults(suiteName: "DeveloperInviterScenarios") ?? .standard

    /// A first day model that never leaves this phone. `canvas` stands in for the
    /// widget, so a drawing made before sign-in in a local flow is sent locally too.
    @MainActor
    static func firstDayModel(
      answered: Bool,
      drawing: Bool = false,
      canvas: DeveloperWidgetCanvasService = DeveloperWidgetCanvasService(),
      pendingUploads: WidgetPendingUploadStore? = nil
    ) -> InviterFirstDayModel {
      let pendingUploads = pendingUploads ?? {
        let store = WidgetPendingUploadStore(defaults: defaults)
        store.clearAll()
        return store
      }()
      let gateway = DeveloperFirstDayGateway(answered: answered, drawing: drawing)
      return InviterFirstDayModel(
        ownerUserID: DeveloperScenarioFixture.currentUserID,
        authorName: "Alex",
        gateway: gateway,
        uploader: FirstDayDrawingUploadService(
          gateway: gateway,
          pendingStore: pendingUploads,
          localStore: canvas
        ),
        canvas: canvas,
        pushAuthorization: DeveloperScenarioPushAuthorization(denied: false),
        identityStore: WidgetSyncIdentityStore(defaults: defaults),
        questionPreferences: DeveloperNotificationPreferences()
      )
    }
  }

  /// A first day draft kept in memory. Saves take a moment, so the spinners show.
  actor DeveloperFirstDayGateway: FirstDayGateway {
    private var draft: FirstDayDraft

    init(answered: Bool, drawing: Bool = false) {
      draft = FirstDayDraft(
        startedOn: nil,
        question: FirstDayQuestion(
          questionVersionID: UUID(uuidString: "F1F1F1F1-0000-0000-0000-000000000001") ?? UUID(),
          promptEN: "What is one small thing your partner did recently that stayed with you?",
          promptNB: "Hva er en liten ting partneren din gjorde nylig som har blitt værende hos deg?",
          answerText: answered ? "The voice note they sent from the train." : nil
        ),
        drawing: drawing ? FirstDayDrawingReference(mediaAssetID: UUID(), revisionID: UUID()) : nil
      )
    }

    func startDraft() -> FirstDayDraft {
      draft
    }

    func setStartedOn(_: String?, operation _: SyncClientOperation) {}

    func saveAnswer(
        ownerID _: UUID, questionVersionID: UUID, text: String, operation _: SyncClientOperation
    ) async throws {
      try await Task.sleep(for: .milliseconds(500))
      if draft.question?.questionVersionID == questionVersionID {
        draft.question?.answerText = text
      }
    }

    func reserveDrawingUpload(revisionID _: UUID, operation _: SyncClientOperation) -> MediaUploadReservation {
      MediaUploadReservation(
        mediaAssetID: UUID(),
        bucket: "widget-drawings",
        storagePath: "local",
        uploadURL: URL(fileURLWithPath: "/")
      )
    }

    func uploadDrawingPayload(reservation _: MediaUploadReservation, data _: Data) -> String {
      "local"
    }

    func finalizeDrawingUpload(_: WidgetDrawingFinalizeInput, operation _: SyncClientOperation) {}

    func drawingDraftForRetry() -> FirstDayDraft? { draft }

    func saveDrawing(
      _: WidgetDrawingUploadPayload, mediaAssetID: UUID, operation _: SyncClientOperation,
      condition: FirstDayDrawingPrecondition?
    ) throws -> FirstDayDrawingReference {
      if let condition, try condition != FirstDayDrawingPrecondition(draft) {
        throw ContentProtectionError.staleRevision
      }
      let drawing = FirstDayDrawingReference(mediaAssetID: mediaAssetID, revisionID: UUID())
      draft = FirstDayDraft(
        startedOn: draft.startedOn,
        question: draft.question,
        drawing: drawing
      )
      return drawing
    }
  }
#endif
