import CoreGraphics
import CryptoKit
import Foundation
#if DEBUG
import OSLog
#endif

/// Everything the uploader needs about a saved drawing. The view model computes
/// the PencilKit-derived fields on the main actor so the uploader never touches
/// PencilKit off the main actor.
nonisolated struct WidgetDrawingUploadPayload: Sendable {
    /// One logical send. Retries retain this value; another send always gets a new one.
    let publicationID: UUID
    let drawingData: Data
    let canvasSide: CGFloat
    let strokeCount: Int
    let pointCount: Int
    let bounds: CGRect
    let accessibilityText: String?

    init(
        drawingData: Data, canvasSide: CGFloat, strokeCount: Int, pointCount: Int, bounds: CGRect,
        accessibilityText: String? = nil, publicationID: UUID = UUID()
    ) {
        self.publicationID = publicationID
        self.drawingData = drawingData
        self.canvasSide = canvasSide
        self.strokeCount = strokeCount
        self.pointCount = pointCount
        self.bounds = bounds
        self.accessibilityText = accessibilityText
    }
}

/// How a send ended, as far as the person is concerned.
nonisolated enum WidgetDrawingDelivery: Equatable, Sendable {
    /// The server has the drawing, so the partner gets it.
    case delivered
    /// The upload failed (usually no network). The drawing stays marked as not
    /// sent and goes out on a later sync.
    case waiting
    /// A newer drawing was saved before this one started uploading, so this
    /// one is skipped.
    case replaced
}

extension Notification.Name {
    /// Posted on the main thread when a drawing that was waiting to be sent
    /// reached the server.
    nonisolated static let paeoniaWidgetUploadDidFinish = Notification.Name("paeonia.widgetCanvas.uploadDidFinish")
}

/// Uploads a saved drawing to the shared backend so the partner can receive it.
nonisolated protocol WidgetCanvasUploading: Sendable {
    /// Marks the drawing as saved here but not on the server yet. Call it before
    /// the drawing is shown locally, so no sync can pull an older drawing over
    /// it. Returns the marker it replaced, for `restorePending`.
    func markPending(_ payload: WidgetDrawingUploadPayload) async throws -> WidgetPendingUploadSnapshot?

    /// Puts back the marker from before `markPending` when showing the drawing
    /// locally failed, so an older unsent drawing is not forgotten.
    func restorePending(_ previous: WidgetPendingUploadSnapshot?, replacing payload: WidgetDrawingUploadPayload) async

    /// Sends a drawing and reports how it went. The upload runs on a task that
    /// outlives the drawing screen, so leaving the screen does not cancel it.
    func send(_ payload: WidgetDrawingUploadPayload) async -> WidgetDrawingDelivery

    /// Retries an already-pending local save and clears pending state only
    /// after the server confirms it.
    func uploadPending(_ payload: WidgetDrawingUploadPayload) async throws

    /// True while a saved drawing has not reached the server.
    var hasPendingUpload: Bool { get async }
}

extension WidgetCanvasUploading {
    func markPending(_: WidgetDrawingUploadPayload) -> WidgetPendingUploadSnapshot? { nil }
    func restorePending(_: WidgetPendingUploadSnapshot?, replacing _: WidgetDrawingUploadPayload) {}
    var hasPendingUpload: Bool { false }
}

/// Orchestrates the canonical upload pipeline: resolve the couple's canvas,
/// reserve + upload + finalize the `.pkdrawing` media asset, then submit the
/// revision. Retries once if the partner advanced the canvas mid-flight.
///
/// Uploads run one at a time. Two quick sends could otherwise finish in the
/// wrong order and leave the older drawing on the partner's widget, and the
/// sync's retry could upload the same drawing twice. A queued upload whose
/// drawing was replaced by a newer save is skipped.
actor WidgetCanvasUploadService: WidgetCanvasUploading {
    private let gateway: any WidgetCanvasGateway
    private let operationFactory: any WidgetCanvasClientOperationProviding
    private let pendingStore: WidgetPendingUploadStore
    private let localStore: any WidgetCanvasManaging
    private var lastUpload: Task<Void, Never>?
    private var deliveredPublicationID: UUID?

    #if DEBUG
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "no.paeonia.app",
        category: "WidgetUpload"
    )
    #endif

    init(
        gateway: any WidgetCanvasGateway,
        operationFactory: any WidgetCanvasClientOperationProviding,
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
        let identity = try (gateway as? LiveWidgetCanvasGateway)?.client.encryption.requireIdentity()
        if let identity, identity.coupleID == nil || identity.epochID == nil { throw ContentProtectionError.revoked }
        return try pendingStore.markPending(
            payload, contentHash: Self.sha256Hex(of: payload.drawingData),
            uploadOwner: identity.map(WidgetUploadOwner.init)
        )
    }

    func restorePending(_ previous: WidgetPendingUploadSnapshot?, replacing payload: WidgetDrawingUploadPayload) {
        pendingStore.restore(previous, replacingPublicationID: payload.publicationID)
    }

    /// Call `markPending` first. A drawing that is not (or no longer) the one
    /// marked as not sent is reported as replaced and not uploaded.
    func send(_ payload: WidgetDrawingUploadPayload) async -> WidgetDrawingDelivery {
        do {
            return try await uploadSerially(payload)
        } catch {
            // Keep the marker so newer local work is not overwritten before it
            // reaches the server. A later sync retries it.
            #if DEBUG
            logger.error("Widget drawing upload failed: \(error.logDescription)")
            #endif
            return .waiting
        }
    }

    func uploadPending(_ payload: WidgetDrawingUploadPayload) async throws {
        _ = try await uploadSerially(payload)
    }

    /// Waits for the upload before it, then uploads only if this drawing is
    /// still the one marked as not sent. The unstructured task keeps a strong
    /// reference to the actor, so the upload finishes even after the drawing
    /// screen goes away. Cancelling the caller (sign-out or a privacy purge
    /// stopping the sync) cancels the upload too. The next upload still waits
    /// until this one has stopped, so two never overlap.
    private func uploadSerially(
        _ payload: WidgetDrawingUploadPayload
    ) async throws -> WidgetDrawingDelivery {
        let previous = lastUpload
        let upload = Task { () async throws -> WidgetDrawingDelivery in
            await previous?.value
            try Task.checkCancellation()
            return try await self.uploadIfStillPending(payload)
        }
        lastUpload = Task { _ = await upload.result }
        return try await withTaskCancellationHandler {
            try await upload.value
        } onCancel: {
            upload.cancel()
        }
    }

    private func uploadIfStillPending(
        _ payload: WidgetDrawingUploadPayload
    ) async throws -> WidgetDrawingDelivery {
        let publicationID = payload.publicationID
        guard let pending = pendingStore.pendingSnapshot else {
            // Either an earlier upload (for example the sync's retry) already
            // sent this drawing, or a newer one was sent after it.
            return deliveredPublicationID == publicationID ? .delivered : .replaced
        }
        guard pending.publicationID == publicationID else {
            return .replaced
        }
        pendingStore.recordAttempt(publicationID)
        if let live = gateway as? LiveWidgetCanvasGateway {
            let identity = try live.client.encryption.requireIdentity()
            try await PaeoniaEncryption.$pendingIdentity.withValue(identity) {
                try await resumeBoundUpload(payload, identity: identity, gateway: live)
            }
        } else {
            _ = try await upload(payload, resumingFrom: pending.progress) { progress in
                try pendingStore.persistProgress(progress, publicationID: publicationID)
            }
        }
        await pendingStore.finishPublication(publicationID)
        deliveredPublicationID = publicationID
        await MainActor.run {
            NotificationCenter.default.post(name: .paeoniaWidgetUploadDidFinish, object: nil)
        }
        return .delivered
    }

    /// Uploads with fresh IDs and keeps no progress. Retries go through
    /// `uploadPending`, which saves progress with the pending marker.
    func upload(_ payload: WidgetDrawingUploadPayload) async throws {
        _ = try await upload(payload, resumingFrom: nil) { _ in }
    }

    /// Runs reserve, upload, finalize, and submit, skipping the steps `saved`
    /// already finished. Every ID and request is saved through `persist` before
    /// it is sent, so a retry after a lost response replays the same operation.
    private func upload(
        _ payload: WidgetDrawingUploadPayload,
        resumingFrom saved: WidgetUploadProgress?,
        ticket: WidgetCanvasPublicationTicket? = nil, persist: (WidgetUploadProgress?) throws -> Void
    ) async throws -> WidgetDrawingRevisionResult {
        let ticket = if let ticket { ticket } else { await localStore.capturePublicationTicket(for: payload) }
        var progress: WidgetUploadProgress
        if let saved, saved.personal == false {
            progress = saved
        } else {
            progress = WidgetUploadProgress(
                revisionID: UUID(),
                reserveOperation: await operationFactory.makeOperation(),
                finalizeOperation: await operationFactory.makeOperation()
            )
            try persist(progress)
        }

        let canvas = try await gateway.getOrCreateCanvas()
        if !progress.isFinalized {
            do {
                try await reserveUploadAndFinalize(payload, canvas: canvas, progress: &progress, persist: persist)
            } catch let error where Self.isGoneReservation(error) {
                // The reservation expired or its object is gone. Nothing was
                // submitted for it, so the next retry starts over with new IDs.
                try persist(nil)
                throw error
            }
        }

        if progress.submission == nil {
            guard let mediaAssetID = progress.reservation?.mediaAssetID else {
                throw WidgetCanvasGatewayError.emptyResponse
            }
            progress.submission = Self.submission(for: payload, canvas: canvas, mediaAssetID: mediaAssetID)
            if progress.submitOperation == nil { progress.submitOperation = await operationFactory.makeOperation() }
            try persist(progress)
        }
        let result = try await submit(progress: &progress, persist: persist)
        try await localStore.acceptPublication(ticket, revisionID: result.revisionID)
        return result
    }

    /// Reserves, uploads, and finalizes the canonical `.pkdrawing` media asset.
    /// Replaying the saved reserve operation returns the same asset with a fresh
    /// upload URL, and finalize accepts a second upload of the same bytes.
    private func reserveUploadAndFinalize(
        _ payload: WidgetDrawingUploadPayload,
        canvas: WidgetCanvasReference,
        progress: inout WidgetUploadProgress,
        persist: (WidgetUploadProgress?) throws -> Void
    ) async throws {
        if progress.reservation == nil || progress.storageID == nil {
            let reservation = try await gateway.reserveDrawingUpload(
                coupleID: canvas.coupleID,
                canvasID: canvas.canvasID,
                revisionID: progress.revisionID,
                operation: progress.reserveOperation
            )
            progress.reservation = WidgetUploadProgress.Reservation(reservation)
            // An earlier try finalized it before this phone saved that, and the server gives a
            // finalized reservation no upload URL.
            if reservation.isFinalized {
                progress.isFinalized = true
                try persist(progress)
                return
            }
            try persist(progress)
            progress.storageID = try await gateway.uploadPayload(
                reservation: reservation,
                data: payload.drawingData
            )
            try persist(progress)
        }

        guard let reservation = progress.reservation, let storageID = progress.storageID else {
            throw WidgetCanvasGatewayError.emptyResponse
        }
        try await gateway.finalizeDrawingUpload(
            WidgetDrawingFinalizeInput(
                reservation: reservation.mediaUploadReservation,
                storageID: storageID,
                revisionID: progress.revisionID,
                reservedByOperationID: progress.reserveOperation.id,
                byteSize: Int64(payload.drawingData.count),
                sha256Hex: Self.sha256Hex(of: payload.drawingData)
            ),
            operation: progress.finalizeOperation
        )
        progress.isFinalized = true
        try persist(progress)
    }

    private func submit(
        progress: inout WidgetUploadProgress,
        persist: (WidgetUploadProgress?) throws -> Void
    ) async throws -> WidgetDrawingRevisionResult {
        guard var submission = progress.submission, let operation = progress.submitOperation else {
            throw WidgetCanvasGatewayError.emptyResponse
        }
        do {
            return try await gateway.submitRevision(submission, operation: operation)
        } catch WidgetCanvasGatewayError.parentRevisionConflict {
            // The partner saved a revision before ours landed. Re-anchor to the
            // new active revision and submit the same finalized asset once more.
            // A changed request needs a new operation; it is saved before it is
            // sent, so a lost response is replayed rather than repeated.
            let refreshed = try await gateway.getOrCreateCanvas()
            submission.parentRevisionID = refreshed.activeRevisionID
            let retryOperation = await operationFactory.makeOperation()
            progress.submission = submission
            progress.submitOperation = retryOperation
            try persist(progress)
            return try await gateway.submitRevision(submission, operation: retryOperation)
        }
    }

    private static func submission(
        for payload: WidgetDrawingUploadPayload,
        canvas: WidgetCanvasReference,
        mediaAssetID: UUID
    ) -> WidgetDrawingRevisionSubmission {
        WidgetDrawingRevisionSubmission(
            canvasID: canvas.canvasID,
            payloadMediaAssetID: mediaAssetID,
            parentRevisionID: canvas.activeRevisionID,
            payloadBytes: Int64(payload.drawingData.count),
            strokeCount: payload.strokeCount,
            pointCount: payload.pointCount,
            bounds: WidgetDrawingBounds(
                x: Double(payload.bounds.origin.x),
                y: Double(payload.bounds.origin.y),
                width: Double(payload.bounds.width),
                height: Double(payload.bounds.height),
                canvasSide: Double(payload.canvasSide),
                accessibilityText: payload.accessibilityText
            ),
            sha256Hex: sha256Hex(of: payload.drawingData),
            clientDecodeValidatedAt: Date()
        )
    }

    /// `22023` from reserve or finalize: the reservation expired or its
    /// storage object is gone, so the saved IDs cannot be used again.
    private static func isGoneReservation(_ error: any Error) -> Bool {
        guard case let .server(code, _) = error as? PaeoniaConvexError else {
            return false
        }
        return code == "22023"
    }

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).paeoniaHexString
    }
}

private extension WidgetCanvasUploadService {
    func resumeBoundUpload(
        _ payload: WidgetDrawingUploadPayload, identity: EncryptionIdentity, gateway: LiveWidgetCanvasGateway
    ) async throws {
        let pending = try pendingStore.bindUpload(
            publicationID: payload.publicationID, identity: identity, personal: false
        )
        guard pending.contentHash == Self.sha256Hex(of: payload.drawingData) else {
            throw ContentProtectionError.conflictingRevision
        }
        let original = pending.uploadPayload(with: payload.drawingData)
        let ticket = await localStore.capturePublicationTicket(for: original)
        let retry = try await WidgetUploadRetry.resolve(
            pending, data: payload.drawingData, gateway: gateway, factory: operationFactory, store: pendingStore
        )
        try Task.checkCancellation()
        guard try gateway.client.encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
        switch retry {
        case let .confirmed(revisionID):
            try await localStore.acceptPublication(ticket, revisionID: revisionID)
        case let .resume(progress, epoch):
            _ = try await PaeoniaEncryption.$retryEpoch.withValue(epoch) {
                try await upload(original, resumingFrom: progress, ticket: ticket) { updated in
                    try pendingStore.persistProgress(updated, publicationID: payload.publicationID)
                }
            }
        }
    }
}

nonisolated extension WidgetPendingUploadStore {
    /// Ensure a retry can recover the same operation and encrypted file before starting the next request.
    func persistProgress(_ progress: WidgetUploadProgress?, publicationID: UUID) throws {
        saveProgress(progress, publicationID: publicationID)
        guard let saved = pendingSnapshot else { throw CocoaError(.fileWriteUnknown) }
        guard saved.publicationID == publicationID else { throw CancellationError() }
        guard saved.progress == progress else { throw CocoaError(.fileWriteUnknown) }
    }

    func finishPublication(_ publicationID: UUID) async {
        let saved = pendingSnapshot
        clearPending(publicationID)
        guard saved?.publicationID == publicationID, pendingSnapshot?.publicationID != publicationID,
              let item = saved?.progress?.reservation?.context?.item else { return }
        await EncryptedMediaUploadStore.shared.discardWidgetReceipt(item)
    }
}

/// Used when no Convex client is configured; saving stays local-only.
nonisolated struct NoOpWidgetCanvasUpload: WidgetCanvasUploading {
    func send(_: WidgetDrawingUploadPayload) -> WidgetDrawingDelivery { .delivered }
    func uploadPending(_: WidgetDrawingUploadPayload) throws {}
}

nonisolated enum WidgetCanvasUploadServiceFactory {
    /// One uploader for the app, shared by the drawing screen and the sync's
    /// retry, so their uploads queue behind each other.
    static let shared: any WidgetCanvasUploading = makeLive()

    static func makeDefault() -> any WidgetCanvasUploading {
        shared
    }

    private static func makeLive() -> any WidgetCanvasUploading {
        guard let client = try? PaeoniaConvexClientProvider.shared.client() else {
            return NoOpWidgetCanvasUpload()
        }

        return WidgetCanvasUploadService(
            gateway: LiveWidgetCanvasGateway(client: client),
            operationFactory: WidgetCanvasClientOperationFactory.shared
        )
    }
}
