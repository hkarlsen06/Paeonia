import Observation
import PencilKit
import UIKit

/// A screen of the signed-out flow.
enum WelcomeStep: Equatable {
    /// What Paeonia is, and the three ways in.
    case welcome
    /// When the couple got together. Only on the start path.
    case startDate
    /// The first drawing for the partner's Home Screen. Only on the start path.
    case drawing
    case signIn(WelcomeSignInMode)
}

/// Why the person is signing in, which picks the sign-in step's headline.
enum WelcomeSignInMode: Equatable {
    /// Starting a couple, with a first drawing that waits to be sent.
    case start
    /// A partner's invite code is saved.
    case joining
    case returning
}

/// Runs the signed-out flow. The person who starts the couple picks the start date
/// and makes the first drawing before an account exists, so signing in saves
/// something they made.
///
/// The start date waits in `store` until there is a session (`sessionStarted`), then
/// goes into the pending sync operations. A sent drawing waits in the welcome flow's own
/// canvas and "not sent yet" marker (`WelcomeDrawingStorage`), which another account's
/// data on this phone never mixes with. Once there is a session, and another account's
/// data has been cleared, `sessionStarted` moves it to the widget's canvas and marks it
/// as the first-day drawing that waits, and the invite screen sends it
/// (`InviterFirstDayModel.load`). Strokes not sent yet are a draft under a made-up ID
/// from `store`, so they survive Back and a relaunch, and go away at sign-in.
///
/// A doodle on the welcome widget comes along on the start path. It waits in `store`
/// until the drawing screen has loaded, which adds it to the draft one stroke at a time,
/// so undo takes it off like strokes drawn there. A partner's invite keeps this
/// work separate until the person restores it, discards it or joins their partner.
///
/// Signing in on the start path, or finishing profile setup for a new account, makes
/// the steps after profile setup due for that account (`inviterSetup`, run by
/// `InviterSetupModel`): the first drawing when none waits, adding the widget and
/// answering the first question, before the paywall. Pairing ends them for good.
@Observable
final class WelcomeFlowModel {
    private(set) var step: WelcomeStep
    private(set) var interruptedByInvite: Bool {
        didSet { store.interruptedByInvite = interruptedByInvite }
    }
    /// The steps before the paywall for a new account that has no partner yet.
    private(set) var inviterSetup: InviterSetupProgress? {
        didSet { store.inviterSetup = inviterSetup }
    }

    @ObservationIgnored private let store: any WelcomeFlowStoring
    /// The first drawing's canvas and marker before sign-in.
    @ObservationIgnored private let canvas: any WidgetCanvasManaging
    @ObservationIgnored private let pendingUploads: WidgetPendingUploadStore
    /// The widget's canvas and marker, where the first drawing goes at sign-in.
    @ObservationIgnored private let widgetCanvas: any WidgetCanvasManaging
    @ObservationIgnored private let widgetPendingUploads: WidgetPendingUploadStore
    @ObservationIgnored private let rasterizer: any WidgetDrawingRasterizing
    @ObservationIgnored private let startDateQueue: FirstDayStartedOnQueue
    @ObservationIgnored private let drawingDrafts: any WidgetDrawingDraftStoring
    /// The drawing screen's view model, kept while the flow runs so Back and Continue
    /// return to the same canvas.
    @ObservationIgnored private var drawingScreen: WidgetDrawingViewModel?

    init(
        store: any WelcomeFlowStoring = UserDefaultsWelcomeFlowStore(),
        canvas: any WidgetCanvasManaging = WelcomeDrawingStorage.canvas,
        pendingUploads: WidgetPendingUploadStore = WelcomeDrawingStorage.pendingUploads,
        widgetCanvas: any WidgetCanvasManaging = WidgetCanvasService.shared,
        widgetPendingUploads: WidgetPendingUploadStore = .shared,
        rasterizer: any WidgetDrawingRasterizing = WidgetDrawingRasterizer(),
        startDateQueue: FirstDayStartedOnQueue = FirstDayStartedOnQueue(),
        drawingDrafts: any WidgetDrawingDraftStoring = FileWidgetDrawingDraftStore.shared
    ) {
        self.store = store
        self.canvas = canvas
        self.pendingUploads = pendingUploads
        self.widgetCanvas = widgetCanvas
        self.widgetPendingUploads = widgetPendingUploads
        self.rasterizer = rasterizer
        self.startDateQueue = startDateQueue
        self.drawingDrafts = drawingDrafts
        // A saved invite code moves on to sign-in for joining (`inviteCodeSaved`).
        step = .welcome
        inviterSetup = store.inviterSetup
        interruptedByInvite = store.interruptedByInvite
    }

    // MARK: Welcome

    /// `doodle` is what the person drew on the welcome widget, if anything. It goes on
    /// top of a doodle still waiting from an earlier visit.
    func chooseStart(carrying doodle: WelcomeCarriedDoodle?) {
        PaeoniaHaptics.selection()
        interruptedByInvite = false
        if let doodle {
            store.carriedDoodle = store.carriedDoodle?.adding(doodle) ?? doodle
        }
        step = .startDate
    }

    func chooseReturning() {
        discardInterruptedSetup()
        step = .signIn(.returning)
    }

    /// A partner's code was saved, from the welcome step, the sign-in step or a link.
    func inviteCodeSaved() {
        if drawingScreen?.hasUnsavedEdits == true { drawingScreen?.persistDraftIfNeeded() }
        if store.startDate != nil || pendingUploads.hasPending || store.carriedDoodle != nil || welcomeDraft != nil {
            interruptedByInvite = true
        }
        step = .signIn(.joining)
    }

    private var welcomeDraft: WidgetDrawingDraftKey? {
        guard let id = store.drawingDraftID else { return nil }
        let key = WidgetDrawingDraftKey(ownerUserID: id, coupleID: id)
        return drawingDrafts.draft(for: key) != nil ? key : nil
    }

    func discardInterruptedSetup() {
        store.startDate = nil
        forgetDrawing()
        interruptedByInvite = false
    }

    // MARK: Start date

    /// The date saved on this phone, until sign-in hands it on.
    var savedStartDate: Date? {
        store.startDate?.date()
    }

    func saveStartDate(_ date: Date) {
        store.startDate = PairingStartDate(date: date)
    }

    func skipStartDate() {
        store.startDate = nil
        finishStartDate()
    }

    /// The days count landed, or the date was skipped.
    func finishStartDate() {
        step = .drawing
    }

    // MARK: Drawing

    /// The real drawing screen's view model, the same one each time the step shows.
    /// There is no account, couple or partner yet, so it draws without the live relay,
    /// and keeps its draft under `store.drawingDraftID`. The view model reads that ID
    /// only for the draft key and the purge count. A waiting welcome doodle goes on
    /// its canvas once it has loaded.
    func drawingViewModel() -> WidgetDrawingViewModel {
        addingWelcomeDoodle(to: drawingScreen ?? makeDrawingViewModel())
    }

    private func addingWelcomeDoodle(to viewModel: WidgetDrawingViewModel) -> WidgetDrawingViewModel {
        if let doodle = store.carriedDoodle {
            viewModel.addStrokesOnceLoaded(doodle.drawing, side: doodle.canvasSide) { [weak self] in
                self?.store.carriedDoodle = nil
            }
        }
        return viewModel
    }

    private func makeDrawingViewModel() -> WidgetDrawingViewModel {
        let draftID = store.drawingDraftID ?? UUID()
        store.drawingDraftID = draftID
        let viewModel = WidgetDrawingViewModel(
            ownerUserID: draftID,
            coupleID: draftID,
            authorName: nil,
            service: canvas,
            uploader: WelcomeDrawingUploader(pendingStore: pendingUploads),
            draftStore: drawingDrafts,
            live: nil
        )
        drawingScreen = viewModel
        return viewModel
    }

    func finishDrawing() {
        step = .signIn(.start)
    }

    /// After sign-in: the first drawing made before it has not reached the server yet.
    /// The invite screen sends it.
    var hasWaitingDrawing: Bool {
        widgetPendingUploads.pendingSnapshot?.isFirstDay == true
    }

    /// The first drawing on the widget's canvas after sign-in, as the widget shows it.
    /// Nil when there is none or it no longer decodes.
    func firstDrawingImage() async -> UIImage? {
        guard let snapshot = await widgetCanvas.loadSavedSnapshot() else {
            return nil
        }
        // The size lives with the widget's copy. While that is gone, the upload still waiting
        // knows it, so a drawing from a larger iPad canvas is not cropped.
        let pendingSide = widgetPendingUploads.pendingSnapshot.map { CGFloat($0.canvasSide) }
        return await rasterizer.renderPNG(
            fromDrawingData: snapshot.drawingData,
            canvasSide: snapshot.canvasSide ?? pendingSide ?? WidgetDrawingViewModel.fallbackCanvasSide,
            pixelWidth: 900
        )
        .flatMap(UIImage.init(data:))
    }

    /// Puts the first drawing back on this person's own widget while it waits for a partner.
    /// Sign-in puts it there before the keys exist, and setting them up the first time removes
    /// that copy, so the widget showed its placeholder.
    func showFirstDrawingOnWidget(authorName: String?) async {
        guard let pending = widgetPendingUploads.pendingSnapshot, pending.isFirstDay,
              !(await widgetCanvas.isShowingSavedDrawing()),
              let snapshot = await widgetCanvas.loadSavedSnapshot(),
              WidgetCanvasUploadService.sha256Hex(of: snapshot.drawingData) == pending.contentHash
        else { return }
        let side = snapshot.canvasSide ?? CGFloat(pending.canvasSide)
        try? await widgetCanvas.saveDescribedDrawing(
            snapshot.drawingData,
            canvasSize: CGSize(width: side, height: side),
            authorName: authorName ?? snapshot.authorName,
            createdAt: snapshot.createdAt ?? pending.markedAt,
            revisionID: nil,
            accessibilityText: pending.accessibilityText,
            publicationID: pending.publicationID
        )
    }

    // MARK: Steps after profile setup

    /// A new account finished profile setup. It gets the steps before the paywall even
    /// when it came in through "I already have an account" or let go of a partner's code.
    /// While a code is saved, the join screen shows in their place.
    func profileCompleted(ownerUserID: String) {
        startInviterSetup(for: ownerUserID)
    }

    /// Once the person has a partner, the steps before the paywall never show for this
    /// account again, also after a breakup.
    func accessChanged(to route: AccessRoute, ownerUserID: String) {
        guard route == .paired || route == .pairedPaywalled, inviterSetup?.ownerUserID == ownerUserID else {
            return
        }
        if interruptedByInvite { discardInterruptedSetup() }
        finishInviterSetup()
    }

    private func startInviterSetup(for ownerUserID: String) {
        guard inviterSetup?.ownerUserID != ownerUserID else {
            return
        }
        inviterSetup = InviterSetupProgress(ownerUserID: ownerUserID)
    }

    /// The drawing screen for the first drawing after sign-in. It saves to the widget's
    /// canvas and marker, where `sessionStarted` puts a drawing made before sign-in, so
    /// the invite screen sends either one the same way.
    func setupDrawingViewModel(ownerUserID: UUID, authorName: String?) -> WidgetDrawingViewModel {
        let model = WidgetDrawingViewModel(
            ownerUserID: ownerUserID,
            coupleID: ownerUserID,
            authorName: authorName,
            service: widgetCanvas,
            uploader: WelcomeDrawingUploader(pendingStore: widgetPendingUploads, ownerUserID: ownerUserID),
            draftStore: drawingDrafts,
            live: nil
        )
        return addingWelcomeDoodle(to: model)
    }

    /// The steps before the paywall wait for `userID`.
    func inviterSetupIsDue(for userID: String?) -> Bool {
        guard let inviterSetup, !inviterSetup.isFinished else {
            return false
        }
        return inviterSetup.ownerUserID == userID
    }

    func finishInviterSetupStep(_ step: InviterSetupStep) {
        inviterSetup?.finishedSteps.insert(step)
    }

    /// Every step is done or skipped, so the paywall or the invite screen comes next.
    func finishInviterSetup() {
        inviterSetup?.isFinished = true
    }
}

// MARK: - Sign-in

extension WelcomeFlowModel {
    /// The previous step. Leaving joining forgets the saved code, through `onForgetInviteCode`.
    func back(onForgetInviteCode: () -> Void) {
        switch step {
        case .welcome:
            return
        case .startDate:
            step = .welcome
        case .drawing:
            step = .startDate
        case .signIn(.start):
            step = .drawing
        case .signIn(.joining):
            onForgetInviteCode()
            if interruptedByInvite {
                interruptedByInvite = false
                step = store.drawingDraftID != nil || pendingUploads.hasPending ? .drawing : .startDate
            } else {
                step = .welcome
            }
        case .signIn(.returning):
            step = .welcome
        }
    }

    /// A session is about to be used, after a sign-in or at launch, and after another
    /// account's data was cleared from the phone. Hands a start date picked before
    /// sign-in to the pending sync operations, which send it to the first day draft, or
    /// to the couple when the partner joined first. Moves a sent first drawing to the
    /// widget's canvas, marked as the first-day drawing that waits.
    ///
    /// Also removes the unsent welcome drawing, which no screen can reach once someone
    /// is signed in.
    func sessionStarted(ownerUserID: String) async {
        if interruptedByInvite {
            if let owner = inviterSetup?.ownerUserID, owner != ownerUserID {
                sessionEnded()
                return
            }
            // The join screen takes priority. If the person goes back to inviting,
            // setup asks before transferring anything to this account.
            startInviterSetup(for: ownerUserID)
            return
        }
        if case .signIn(.start) = step {
            startInviterSetup(for: ownerUserID)
        }
        if let owner = UUID(uuidString: ownerUserID) { await handOverSentDrawing(ownerUserID: owner) }
        forgetUnsentDrawing()
        await handOverStartDate(ownerUserID: ownerUserID)
    }

    private func handOverStartDate(ownerUserID: String) async {
        guard let startDate = store.startDate, let ownerUserID = UUID(uuidString: ownerUserID) else {
            return
        }
        do {
            try await startDateQueue.save(startDate, ownerUserID: ownerUserID)
            store.startDate = nil
        } catch {
            // Stays saved, and goes in on the next session start.
        }
    }

    /// The session ended, just before the signed-out flow shows again at welcome. A start
    /// date or first drawing that could not be handed to that account is dropped, so it never
    /// reaches whoever signs in next.
    func sessionEnded() {
        discardInterruptedSetup()
        inviterSetup = nil
        step = .welcome
    }

    /// Called only from the unpaired setup screen, after an explicit Restore.
    /// A newer unsent edit takes priority over a previously finished drawing.
    func restoreInterruptedSetup(ownerUserID: String) async throws {
        guard interruptedByInvite, inviterSetupIsDue(for: ownerUserID),
              let owner = UUID(uuidString: ownerUserID) else { return }
        if let key = welcomeDraft, let strokes = drawingDrafts.draft(for: key) {
            try drawingDrafts.saveDraft(
                strokes, base: PKDrawing().paeoniaStrokeFingerprint,
                description: drawingDrafts.description(for: key) ?? "",
                for: WidgetDrawingDraftKey(ownerUserID: owner, coupleID: owner)
            )
            await clearSentDrawing()
        } else {
            await handOverSentDrawing(ownerUserID: owner)
            guard !pendingUploads.hasPending else { throw RestoreError.drawing }
        }
        guard interruptedByInvite, inviterSetupIsDue(for: ownerUserID) else { return }
        forgetUnsentDrawing(keepingDoodle: true)
        interruptedByInvite = false
        await handOverStartDate(ownerUserID: ownerUserID)
    }

    private enum RestoreError: Error {
        case drawing
    }

    /// Puts the sent first drawing on the widget's canvas with the first-day marker, so
    /// the invite screen sends it for this account. Kept for the next session start if
    /// the widget's canvas cannot save it.
    private func handOverSentDrawing(ownerUserID: UUID) async {
        guard let pending = pendingUploads.pendingSnapshot else {
            return
        }
        guard pending.isFirstDay,
              let snapshot = await canvas.loadSavedSnapshot(),
              WidgetCanvasUploadService.sha256Hex(of: snapshot.drawingData) == pending.contentHash
        else {
            // The marker describes a drawing that is no longer saved.
            await clearSentDrawing()
            return
        }
        let side = snapshot.canvasSide ?? CGFloat(pending.canvasSide)
        let publication = pending.uploadPayload(with: snapshot.drawingData)
        do {
            try await widgetCanvas.saveDescribedDrawing(
                snapshot.drawingData,
                canvasSize: CGSize(width: side, height: side),
                authorName: snapshot.authorName,
                createdAt: snapshot.createdAt ?? pending.markedAt,
                revisionID: nil,
                accessibilityText: pending.accessibilityText,
                publicationID: publication.publicationID
            )
        } catch {
            return
        }
        do {
            try widgetPendingUploads.markPending(
                publication, contentHash: pending.contentHash, isFirstDay: true,
                uploadOwner: WidgetUploadOwner(welcomeUserID: ownerUserID)
            )
        } catch {
            // The original draft stays retryable until the protected copy has been verified.
            return
        }
        await clearSentDrawing()
    }

    private func clearSentDrawing() async {
        pendingUploads.clearAll()
        await canvas.clearForPrivacy()
    }

    /// Drops the first drawing, sent or not, and a welcome doodle still waiting.
    private func forgetDrawing() {
        forgetUnsentDrawing()
        pendingUploads.clearAll()
        Task { [canvas] in
            await canvas.clearForPrivacy()
        }
    }

    /// Clearing by owner also stops an open drawing screen from writing the draft back.
    private func forgetUnsentDrawing(keepingDoodle: Bool = false) {
        if !keepingDoodle { store.carriedDoodle = nil }
        guard let draftID = store.drawingDraftID else {
            return
        }
        drawingDrafts.clearDraft(for: draftID)
        store.drawingDraftID = nil
        drawingScreen = nil
    }
}
