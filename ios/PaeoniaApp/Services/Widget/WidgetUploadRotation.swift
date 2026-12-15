import Foundation

nonisolated enum WidgetUploadRetry: Sendable {
    case confirmed(UUID)
    case resume(WidgetUploadProgress?, previousEpoch: UUID?)

    /// Widget publications persist their own submit operation outside the
    /// sync queue. Only that final operation can acknowledge a lost response.
    static func resolve(
        _ snapshot: WidgetPendingUploadSnapshot, data: Data, gateway: LiveWidgetCanvasGateway,
        factory: any WidgetCanvasClientOperationProviding, store: WidgetPendingUploadStore
    ) async throws -> Self {
        let client = gateway.client
        let identity = try client.encryption.requireIdentity()
        guard PaeoniaEncryption.pendingIdentity == identity,
              let coupleID = identity.coupleID, let epoch = identity.epochID,
              let marked = try snapshot.source(for: identity, personal: false).epochID else {
            throw ContentProtectionError.revoked
        }
        if let first = snapshot.progress, first.personal == true, first.isFinalized {
            // Pairing can materialize the inviter's drawing before the
            // personal save response reaches this phone.
            if let current = try await gateway.getCanvasState(), current.activeRevisionID == first.revisionID,
               current.payloadMediaAssetID == first.reservation?.mediaAssetID {
                return .confirmed(first.revisionID)
            }
        }
        // A previous retry may already have received a replacement
        // reservation before a second key change interrupted submission.
        let reserved = snapshot.progress?.reservation?.context?.epochID
        let previous = reserved.flatMap { $0 == epoch ? nil : $0 } ?? marked
        guard previous != epoch else { return .resume(snapshot.progress, previousEpoch: nil) }
        var progress = try await trackedProgress(snapshot, factory: factory, store: store)
        guard let submit = progress.submitOperation else { throw ContentProtectionError.wrongContext }
        if try await client.wasCommitted(submit, kind: "submit_widget_drawing_revision", previousEpoch: previous) {
            guard progress.submission != nil, progress.isFinalized else { throw ContentProtectionError.wrongContext }
            return .confirmed(progress.revisionID)
        }
        if progress.reservation?.context?.epochID != epoch {
            let upload = MediaUpload.widgetDrawing(revisionID: progress.revisionID, coupleID: coupleID)
            let context = try upload.context(for: progress.reserveOperation, encryption: client.encryption)
            _ = try await PaeoniaEncryption.$retryEpoch.withValue(previous) {
                try await EncryptedMediaUploadStore.shared.prepare(
                    data, metadata: upload.metadata, context: context, encryption: client.encryption
                )
            }
            // Keep the old durable context until the replacement is saved.
            progress.reservation = nil
            progress.storageID = nil
            progress.isFinalized = false
        }
        return .resume(progress, previousEpoch: previous)
    }

    private static func trackedProgress(
        _ snapshot: WidgetPendingUploadSnapshot, factory: any WidgetCanvasClientOperationProviding,
        store: WidgetPendingUploadStore
    ) async throws -> WidgetUploadProgress {
        var progress: WidgetUploadProgress
        if let prior = snapshot.progress, prior.personal == false {
            progress = prior
        } else {
            progress = WidgetUploadProgress(
                revisionID: UUID(), reserveOperation: await factory.makeOperation(),
                finalizeOperation: await factory.makeOperation()
            )
        }
        if progress.submitOperation == nil {
            progress.submitOperation = await factory.makeOperation()
            try store.persistProgress(progress, publicationID: snapshot.publicationID)
        }
        return progress
    }
}
