import Foundation

/// Sends the inviter's first drawing to their first day draft, for the widget drawing
/// screen in place of the couple's uploader. The screen still saves the drawing on this
/// phone first and shows it on the person's own widget.
///
/// It uses the same "not sent yet" marker as the couple's uploader
/// (`WidgetPendingUploadStore.shared`), so a drawing never gets lost between the two:
/// the invite screen retries it here while the person waits, and if the partner joins
/// before it went out, the paired widget sync sends it to the couple's canvas instead.
/// Once paired, the server refuses it here (`23505`), so the two never both send it.
/// The marker says it is a first day drawing (`isFirstDay`), which an ended
/// relationship's purge keeps, since it belongs to no couple.
///
/// Uploads run one at a time, and a queued upload whose drawing was replaced by a
/// newer save is skipped.
actor FirstDayDrawingUploadService: WidgetCanvasUploading {
    private let gateway: any FirstDayGateway
    private let operationFactory: any WidgetCanvasClientOperationProviding
    private let pendingStore: WidgetPendingUploadStore
    private let localStore: any WidgetCanvasManaging
    private var lastUpload: Task<Void, Never>?
    private var deliveredPublicationID: UUID?

    init(
        gateway: any FirstDayGateway,
        operationFactory: any WidgetCanvasClientOperationProviding = WidgetCanvasClientOperationFactory.shared,
        pendingStore: WidgetPendingUploadStore = .shared,
        localStore: any WidgetCanvasManaging = WidgetCanvasService.shared
    ) {
        self.gateway = gateway
        self.operationFactory = operationFactory
        self.pendingStore = pendingStore
        self.localStore = localStore
    }

    var hasPendingUpload: Bool {
        pendingStore.hasPending
    }

    func markPending(_ payload: WidgetDrawingUploadPayload) throws -> WidgetPendingUploadSnapshot? {
        let identity = try (gateway as? LiveFirstDayGateway)?.drawingEncryption.requireIdentity()
        guard identity?.coupleID == nil else { throw ContentProtectionError.revoked }
        return try pendingStore.markPending(
            payload, contentHash: Self.sha256Hex(of: payload.drawingData), isFirstDay: true,
            uploadOwner: identity.map(WidgetUploadOwner.init)
        )
    }

    func restorePending(_ previous: WidgetPendingUploadSnapshot?, replacing payload: WidgetDrawingUploadPayload) {
        pendingStore.restore(previous, replacingPublicationID: payload.publicationID)
    }

    func send(_ payload: WidgetDrawingUploadPayload) async -> WidgetDrawingDelivery {
        do {
            return try await uploadSerially(payload, automatic: false)
        } catch {
            // The marker stays, so the drawing goes out on a later retry.
            return .waiting
        }
    }

    func uploadPending(_ payload: WidgetDrawingUploadPayload) async throws {
        _ = try await uploadSerially(payload, automatic: true)
    }

    /// Sends the first drawing that is saved on this phone but not on the server yet.
    /// Returns false while it still waits.
    @discardableResult
    func retryPending() async -> Bool {
        guard let snapshot = pendingStore.pendingSnapshot else {
            return true
        }
        guard snapshot.isFirstDay else {
            // Not the first drawing, so the couple's uploader owns it.
            return false
        }
        guard let drawingData = await localStore.loadSavedDrawing(),
              Self.sha256Hex(of: drawingData) == snapshot.contentHash
        else {
            // The marker describes a drawing that is no longer on this phone.
            pendingStore.clearPending(snapshot.publicationID)
            return true
        }
        do {
            try await uploadPending(snapshot.uploadPayload(with: drawingData))
            return true
        } catch {
            return false
        }
    }

    private func uploadSerially(
        _ payload: WidgetDrawingUploadPayload, automatic: Bool
    ) async throws -> WidgetDrawingDelivery {
        let contentHash = Self.sha256Hex(of: payload.drawingData)
        let previous = lastUpload
        let upload = Task { () async throws -> WidgetDrawingDelivery in
            await previous?.value
            try Task.checkCancellation()
            return try await self.uploadIfStillPending(payload, contentHash: contentHash, automatic: automatic)
        }
        lastUpload = Task { _ = await upload.result }
        return try await withTaskCancellationHandler {
            try await upload.value
        } onCancel: {
            upload.cancel()
        }
    }

    private func uploadIfStillPending(
        _ payload: WidgetDrawingUploadPayload,
        contentHash: String,
        automatic: Bool
    ) async throws -> WidgetDrawingDelivery {
        let publicationID = payload.publicationID
        guard let pending = pendingStore.pendingSnapshot else {
            return deliveredPublicationID == publicationID ? .delivered : .replaced
        }
        guard pending.publicationID == publicationID else {
            return .replaced
        }
        pendingStore.recordAttempt(publicationID)
        let outcome: WidgetDrawingDelivery
        if let live = gateway as? LiveFirstDayGateway {
            let identity = try live.drawingEncryption.requireIdentity()
            let bound = try pendingStore.bindUpload(publicationID: publicationID, identity: identity, personal: true)
            guard bound.contentHash == contentHash else { throw ContentProtectionError.conflictingRevision }
            outcome = try await PaeoniaEncryption.$pendingIdentity.withValue(identity) {
                try await upload(
                    bound.uploadPayload(with: payload.drawingData), contentHash: contentHash,
                    saved: bound.progress, automatic: automatic
                )
            }
        } else {
            outcome = try await upload(payload, contentHash: contentHash, saved: pending.progress, automatic: automatic)
        }
        await pendingStore.finishPublication(publicationID)
        guard outcome == .delivered else { return outcome }
        deliveredPublicationID = publicationID
        await MainActor.run {
            NotificationCenter.default.post(name: .paeoniaWidgetUploadDidFinish, object: nil)
        }
        return .delivered
    }

    /// Reserve, upload, finalize, then save on the draft.
    private func upload(
        _ payload: WidgetDrawingUploadPayload, contentHash: String, saved: WidgetUploadProgress?, automatic: Bool
    ) async throws -> WidgetDrawingDelivery {
        let condition = automatic ? try await retryCondition(saved) : nil
        try Task.checkCancellation()
        guard pendingStore.pendingSnapshot?.publicationID == payload.publicationID else { return .replaced }
        let ticket = await localStore.capturePublicationTicket(for: payload)
        var progress: WidgetUploadProgress
        if let saved, saved.personal == true {
            progress = saved
            progress.firstDayCondition = condition ?? saved.firstDayCondition
        } else {
            progress = await newProgress(condition: condition)
        }
        if progress != saved {
            try pendingStore.persistProgress(progress, publicationID: payload.publicationID)
        }
        if !progress.isFinalized {
            do {
                try await finalize(payload, contentHash: contentHash, progress: &progress)
            } catch PaeoniaConvexError.server("22023", let message) {
                // An expired reservation needs new operations, but must not relax the pinned draft.
                let fresh = await newProgress(condition: progress.firstDayCondition)
                try pendingStore.persistProgress(fresh, publicationID: payload.publicationID)
                throw PaeoniaConvexError.server(code: "22023", message: message)
            }
        }
        guard let reservation = progress.reservation, let operation = progress.submitOperation else {
            throw WidgetCanvasGatewayError.emptyResponse
        }
        try Task.checkCancellation()
        guard pendingStore.pendingSnapshot?.publicationID == payload.publicationID else { return .replaced }
        let accepted = try await gateway.saveDrawing(
            payload, mediaAssetID: reservation.mediaAssetID, operation: operation, condition: condition
        )
        // A superseded request returns the newer draft, which may be a drawing
        // from another device. Its revision must never label our local bytes.
        guard accepted.mediaAssetID == reservation.mediaAssetID else { return .replaced }
        try await localStore.acceptPublication(ticket, revisionID: accepted.revisionID)
        return .delivered
    }

    private func retryCondition(_ saved: WidgetUploadProgress?) async throws -> FirstDayDrawingPrecondition {
        let draft = try await gateway.drawingDraftForRetry()
        let observed = try FirstDayDrawingPrecondition(draft)
        guard let saved, let pinned = saved.firstDayCondition, pinned != observed else { return observed }
        // The save may have committed before its response was lost. In that case the exact
        // same operation can recover its receipt. Never adopt a different drawing on a later retry.
        guard let drawing = draft?.drawing, drawing.revisionID == saved.revisionID,
              drawing.mediaAssetID == saved.reservation?.mediaAssetID else {
            throw ContentProtectionError.staleRevision
        }
        return pinned
    }

    private func newProgress(condition: FirstDayDrawingPrecondition?) async -> WidgetUploadProgress {
        var progress = WidgetUploadProgress(
            revisionID: UUID(), reserveOperation: await operationFactory.makeOperation(),
            finalizeOperation: await operationFactory.makeOperation(), personal: true
        )
        progress.submitOperation = await operationFactory.makeOperation()
        progress.firstDayCondition = condition
        return progress
    }

    private func finalize(
        _ payload: WidgetDrawingUploadPayload, contentHash: String, progress: inout WidgetUploadProgress
    ) async throws {
        if progress.storageID == nil {
            let reservation = try await gateway.reserveDrawingUpload(
                revisionID: progress.revisionID, operation: progress.reserveOperation
            )
            progress.reservation = .init(reservation)
            progress.isFinalized = reservation.isFinalized
            try pendingStore.persistProgress(progress, publicationID: payload.publicationID)
            if progress.isFinalized { return }
            progress.storageID = try await gateway.uploadDrawingPayload(
                reservation: reservation, data: payload.drawingData
            )
            try pendingStore.persistProgress(progress, publicationID: payload.publicationID)
        }
        guard let reservation = progress.reservation, let storageID = progress.storageID else {
            throw WidgetCanvasGatewayError.emptyResponse
        }
        try await gateway.finalizeDrawingUpload(
            WidgetDrawingFinalizeInput(
                reservation: reservation.mediaUploadReservation, storageID: storageID,
                revisionID: progress.revisionID, reservedByOperationID: progress.reserveOperation.id,
                byteSize: Int64(payload.drawingData.count), sha256Hex: contentHash
            ),
            operation: progress.finalizeOperation
        )
        progress.isFinalized = true
        try pendingStore.persistProgress(progress, publicationID: payload.publicationID)
    }

    static func sha256Hex(of data: Data) -> String {
        WidgetCanvasUploadService.sha256Hex(of: data)
    }
}
