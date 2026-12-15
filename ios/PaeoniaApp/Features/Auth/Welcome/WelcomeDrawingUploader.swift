import Foundation

/// The first drawing's uploader, before there is a couple to send to. A send only marks
/// the drawing as the first-day drawing that waits, in `pendingStore`. Before sign-in
/// that is the welcome flow's own marker (`WelcomeDrawingStorage`), which
/// `WelcomeFlowModel` moves at sign-in to the marker `FirstDayDrawingUploadService`
/// reads. A drawing made after sign-in (`WelcomeFlowModel.setupDrawingViewModel`) is
/// marked there directly. Either way the invite screen sends it to the first day draft.
///
/// To the drawing screen a send is done, and nothing is pending. Its waiting state says
/// the drawing goes out once the phone is online, which is not true before the invite
/// screen.
actor WelcomeDrawingUploader: WidgetCanvasUploading {
    private let pendingStore: WidgetPendingUploadStore
    private let ownerUserID: UUID?

    init(pendingStore: WidgetPendingUploadStore = WelcomeDrawingStorage.pendingUploads, ownerUserID: UUID? = nil) {
        self.pendingStore = pendingStore
        self.ownerUserID = ownerUserID
    }

    var hasPendingUpload: Bool {
        false
    }

    func markPending(_ payload: WidgetDrawingUploadPayload) throws -> WidgetPendingUploadSnapshot? {
        try pendingStore.markPending(
            payload,
            contentHash: WidgetCanvasUploadService.sha256Hex(of: payload.drawingData),
            isFirstDay: true,
            uploadOwner: ownerUserID.map(WidgetUploadOwner.init(welcomeUserID:))
        )
    }

    func restorePending(_ previous: WidgetPendingUploadSnapshot?, replacing payload: WidgetDrawingUploadPayload) {
        pendingStore.restore(
            previous,
            replacingPublicationID: payload.publicationID
        )
    }

    func send(_: WidgetDrawingUploadPayload) -> WidgetDrawingDelivery {
        .delivered
    }

    func uploadPending(_: WidgetDrawingUploadPayload) throws {
        throw NoAccount()
    }

    nonisolated private struct NoAccount: Error {}
}
