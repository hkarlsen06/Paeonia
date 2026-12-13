import Foundation
import Observation

/// The first question, which the inviter answers before the paywall (`InviterSetupModel`)
/// or later on the invite screen. When the partner joins, it is the couple's question for
/// their first day, and the partner sees the answer once they have answered it too.
///
/// `load` makes sure the server has a draft, which also picks the question, and reads
/// whether it is answered. It also sends the first drawing for the partner, made
/// before sign-in or before the paywall (`InviterSetupView`) and saved on this phone,
/// whenever the screen loads or comes back to the front, until it reaches the draft.
@Observable
final class InviterFirstDayModel {
    /// The question was just answered, for the row's completion beat. A fresh id each
    /// time makes `onChange` fire.
    struct Completion: Equatable {
        let id = UUID()
    }

    private(set) var draft: FirstDayDraft?
    /// The first load finished, whether or not it reached the server.
    private(set) var hasLoaded = false
    /// iOS allows notifications, so the person hears when their partner joins.
    private(set) var notificationsAllowed = false
    private(set) var completion: Completion?
    /// Setup shows this inline until a retry succeeds. The invite screen uses a banner.
    private(set) var loadFailure: PaeoniaFailure?

    let ownerUserID: UUID?
    let authorName: String?
    @ObservationIgnored let gateway: (any FirstDayGateway)?
    @ObservationIgnored private let uploader: FirstDayDrawingUploadService?
    @ObservationIgnored private let pushAuthorization: any PushAuthorizationProviding
    @ObservationIgnored private let identityStore: WidgetSyncIdentityStore
    @ObservationIgnored private let questionPreferences: (any NotificationPreferencesProviding)?
    @ObservationIgnored private var answeredBeforeFlow = false

    init(
        ownerUserID: UUID?,
        authorName: String?,
        gateway: (any FirstDayGateway)? = FirstDayGatewayFactory.makeDefault(),
        uploader: FirstDayDrawingUploadService? = nil,
        canvas: any WidgetCanvasManaging = WidgetCanvasService.shared,
        pushAuthorization: any PushAuthorizationProviding = PushAuthorizationService(),
        identityStore: WidgetSyncIdentityStore = .shared,
        questionPreferences: (any NotificationPreferencesProviding)? =
            NotificationPreferencesServiceFactory.makeDefault()
    ) {
        self.ownerUserID = ownerUserID
        self.authorName = authorName
        self.gateway = gateway
        self.uploader = uploader ?? gateway.map {
            FirstDayDrawingUploadService(gateway: $0, localStore: canvas)
        }
        self.pushAuthorization = pushAuthorization
        self.identityStore = identityStore
        self.questionPreferences = questionPreferences
    }

    var hasAnsweredQuestion: Bool {
        draft?.hasAnswered ?? false
    }

    /// What the share sheet says next to the invite link. It names the gift waiting for
    /// the partner, and only one the server already holds, so the line is true when
    /// they open it.
    var shareMessage: LocalizedStringResource {
        if draft?.drawing != nil {
            .pairingInviteShareMessageDrawing
        } else if hasAnsweredQuestion {
            .pairingInviteShareMessageAnswers
        } else {
            .pairingInviteShareMessage
        }
    }

    // MARK: Loading

    func load() async {
        // The widget extension names the author of the first drawing from this when it
        // puts the server's copy on the widget. Pairing replaces it.
        identityStore.save(
            WidgetSyncIdentity(currentUserID: ownerUserID, currentDisplayName: authorName, partnerDisplayName: nil)
        )
        await loadDraft()
        hasLoaded = true
        await refreshNotificationPermission()
        await retryDrawingUpload()
    }

    /// Loads only the draft and its question, for the step before the paywall, where the
    /// first drawing can't go out yet.
    func loadQuestion() async {
        await loadDraft(reportingFailure: true)
        if draft?.question != nil {
            loadFailure = nil
        } else if loadFailure == nil {
            loadFailure = .other
        }
        hasLoaded = true
    }

    /// The app came back to the front: notifications may have been turned on in
    /// Settings, and the connection may be back.
    func refreshOnForeground() async {
        await refreshNotificationPermission()
        await retryDrawingUpload()
    }

    func clearLoadFailure() {
        loadFailure = nil
    }

    private func loadDraft(reportingFailure: Bool = false) async {
        guard let gateway else {
            if reportingFailure {
                loadFailure = .other
            }
            return
        }
        do {
            draft = try await gateway.startDraft()
        } catch is CancellationError {
            return
        } catch {
            // The screen keeps what it had. Opening the question tries again.
            if reportingFailure {
                loadFailure = PaeoniaFailure(error)
            }
        }
    }

    /// The question time step may have just asked for notifications.
    func refreshNotificationPermission() async {
        let isUndecided = await pushAuthorization.isNotDetermined()
        let isDenied = await pushAuthorization.isDenied()
        notificationsAllowed = !isUndecided && !isDenied
    }

    // MARK: Question

    /// The model for the answer flow, loading the draft first when the screen could
    /// not. Nil when that fails too, with `loadFailure` set.
    func makeQuestionsModel() async -> FirstDayQuestionsModel? {
        if draft?.question == nil {
            await loadQuestion()
        }
        guard let draft, let question = draft.question, let ownerUserID, let gateway else {
            if loadFailure == nil {
                loadFailure = .other
            }
            return nil
        }
        answeredBeforeFlow = draft.hasAnswered
        return FirstDayQuestionsModel(
            question: question,
            ownerUserID: ownerUserID,
            gateway: gateway,
            preferences: questionPreferences
        )
    }

    func questionsFlowClosed(with question: FirstDayQuestion) {
        guard var draft else {
            return
        }
        draft.question = question
        self.draft = draft
        if !answeredBeforeFlow, draft.hasAnswered {
            completion = Completion()
        }
    }

    // MARK: Drawing

    /// Reads the draft again once the drawing is out, so `shareMessage` can name it.
    private func retryDrawingUpload() async {
        guard let uploader, await uploader.hasPendingUpload else {
            return
        }
        if await uploader.retryPending() {
            await loadDraft()
        }
    }
}
