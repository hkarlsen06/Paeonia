import Foundation

/// Keep the upload and its retry inside the same reservation. Only a disclosure
/// selected in a problem report has a separate, deliberately readable path.
nonisolated struct MediaUploader: Sendable {
    let client: PaeoniaConvexClient
    private let store: EncryptedMediaUploadStore

    init(client: PaeoniaConvexClient, store: EncryptedMediaUploadStore = .shared) {
        self.client = client
        self.store = store
    }

    func upload(
        _ data: Data, as upload: MediaUpload, reserveOperation: SyncClientOperation,
        finalizeOperation: SyncClientOperation
    ) async throws -> UUID {
        let backgroundTask = await BackgroundTaskToken(name: "Media upload")
        defer { Task { @MainActor in backgroundTask.end() } }
        // A crash can leave a freshly sealed file beside an older reservation.
        // Check the file's own key first and make its replacement durable
        // before authorizing the server to retire the previous upload.
        let staged: EncryptedMediaUploadStore.Prepared?
        if PaeoniaEncryption.pendingIdentity != nil, upload.coupleID != nil {
            let context = try upload.context(for: reserveOperation, encryption: client.encryption)
            staged = try await store.prepare(
                data, metadata: upload.metadata, context: context, encryption: client.encryption
            )
        } else {
            staged = nil
        }
        if let staged, let errand = UploadErrands.current {
            func arrived() async throws -> UUID? {
                try await arrival(
                    of: staged, as: upload, reserveOperation: reserveOperation, finalizeOperation: finalizeOperation,
                    for: errand
                )
            }
            if let id = try await arrived() { return id }
            if let id = try await handOver(staged, as: upload, operation: reserveOperation, for: errand) { return id }
            // Another run of the queue had started it, and it got there while this one asked for an address.
            guard let id = try await arrived() else { throw UploadUnderway() }
            return id
        }
        let reservation = try await reserve(upload, operation: reserveOperation, replacing: staged != nil)
        if reservation.isFinalized { return reservation.mediaAssetID }
        let prepared = if let staged {
            staged
        } else {
            try await prepare(data, metadata: upload.metadata, reservation: reservation)
        }
        let storageID = try await post(prepared, reservation: reservation)
        return try await finalize(
            upload, reservation: reservation, storageID: storageID,
            reference: prepared.reference, operation: finalizeOperation
        )
    }

    /// Finalizes a file that iOS has sent. Nil when it has to go, or go again.
    private func arrival(
        of file: EncryptedMediaUploadStore.Prepared, as upload: MediaUpload, reserveOperation: SyncClientOperation,
        finalizeOperation: SyncClientOperation, for errand: any UploadErrand
    ) async throws -> UUID? {
        switch errand.standing(of: file) {
        case .none:
            return nil
        case .underway:
            throw UploadUnderway()
        case let .failed(error):
            throw error
        case .finalized:
            return file.reference.item.id
        case let .stored(storageID, kept):
            func finish(_ reservation: MediaUploadReservation) async throws -> UUID {
                if !reservation.isFinalized {
                    _ = try await finalize(
                        upload, reservation: reservation, storageID: storageID,
                        reference: file.reference, operation: finalizeOperation
                    )
                }
                errand.finalized(file)
                return reservation.mediaAssetID
            }
            do {
                do {
                    if let kept { return try await finish(kept) }
                } catch PaeoniaConvexError.server(code: "22023", _), PaeoniaConvexError.server(code: "23514", _) {
                    // The server lets go of a reservation an hour after the first one, and renews it when asked.
                }
                return try await finish(reserve(upload, operation: reserveOperation, replacing: true))
            } catch let error as PaeoniaConvexError where error == .storedFileMissing {
                // The server cleared it away while the phone was off.
                errand.forget(file)
                return nil
            }
        }
    }

    /// Lets iOS send the file, also while the app is closed, and throws `UploadUnderway`. The write comes back to
    /// `arrival` when the file is there. Returns only when the server has the file already, and nil when it
    /// still has to be finalized.
    private func handOver(
        _ file: EncryptedMediaUploadStore.Prepared, as upload: MediaUpload, operation: SyncClientOperation,
        for errand: any UploadErrand
    ) async throws -> UUID? {
        let reservation = try await reserve(upload, operation: operation, replacing: true)
        if reservation.isFinalized {
            errand.finalized(file)
            return reservation.mediaAssetID
        }
        guard let context = reservation.context, context.item == file.reference.item else {
            throw ContentProtectionError.wrongContext
        }
        try context.validate(using: client.encryption)
        guard try errand.begin(file, reservation: reservation) else { return nil }
        throw UploadUnderway()
    }

    func reserve(
        _ upload: MediaUpload, operation: SyncClientOperation, replacing: Bool = false
    ) async throws -> MediaUploadReservation {
        let encryption = client.encryption
        await encryption.waitUntilConfirmed()
        let context = try upload.context(for: operation, encryption: encryption)
        var request = upload
        request.mediaAssetID = context.item.id
        if let text = upload.accessibilityText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            let usesAssetID = ["thread_message_media", "memory_media"].contains(upload.parentKind)
            let object = usesAssetID ? context.item.id : upload.parentID
            request.accessibilityText = try MediaDescriptionProtection.seal(
                text, object: object, revision: operation.id, encryption: encryption
            )
        } else {
            request.accessibilityText = nil
        }
        let intent = try encryption.seal(Data([1]), for: context.item.reservation(audience: context.audience))
        try context.validate(using: encryption)
        let proof = replacing ? try context.rotationProof(using: encryption) : nil
        var reservation: MediaUploadReservation
        do {
            reservation = try await reserve(MediaReserveRequest(
                upload: request, operation: operation, signedIntent: intent, signedRotation: proof
            ))
        } catch let error as PaeoniaConvexError {
            throw try context.reservationError(error, using: encryption)
        }
        try context.validate(using: encryption)
        guard reservation.mediaAssetID == context.item.id, reservation.storagePath.hasSuffix(".bin") else {
            throw MediaUploadError.reservationFailed
        }
        reservation.context = context
        if reservation.isFinalized { await store.finalized(context.item) }
        return reservation
    }

    func uploadDrawing(_ data: Data, reservation: MediaUploadReservation) async throws -> String {
        let metadata = EncryptedMediaMetadata(mimeType: EncryptedMedia.mimeType, fileExtension: "pkdrawing")
        let prepared = try await prepare(data, metadata: metadata, reservation: reservation)
        return try await post(prepared, reservation: reservation)
    }

    func finalizeDrawing(_ input: WidgetDrawingFinalizeInput, operation: SyncClientOperation) async throws {
        let reference = try await store.widgetReference(
            mediaAssetID: input.reservation.mediaAssetID, encryption: client.encryption
        )
        guard reference.item.parentID == input.revisionID,
              reference.item.reserveOperationID == input.reservedByOperationID else {
            throw ContentProtectionError.wrongContext
        }
        _ = try await finalize(
            .widgetDrawing(revisionID: input.revisionID), reservation: input.reservation, storageID: input.storageID,
            reference: reference, operation: operation
        )
    }

    func uploadDisclosedScreenshot(
        _ data: Data, as upload: MediaUpload, reserveOperation: SyncClientOperation,
        finalizeOperation: SyncClientOperation
    ) async throws -> UUID {
        guard upload.parentKind == "problem_report", upload.purpose == "problem_report_screenshot",
              upload.mediaType == "image", upload.mimeType == "image/jpeg", upload.fileExtension == "jpg",
              upload.accessibilityText == nil, upload.coupleID == nil else {
            throw ContentProtectionError.wrongContext
        }
        let generation = client.encryption.accessGeneration
        let reservation = try await reserve(MediaReserveRequest(
            upload: upload, operation: reserveOperation, signedIntent: nil
        ))
        guard generation == client.encryption.accessGeneration else { throw ContentProtectionError.revoked }
        if reservation.isFinalized { return reservation.mediaAssetID }
        let storageID = try await client.upload(data, contentType: upload.mimeType, to: reservation.requireUploadURL())
        return try await finalize(MediaFinalizeRequest(
            upload: upload, reservation: reservation, storageID: storageID, content: MediaUploadContent(data),
            reserveOperationID: reserveOperation.id, operation: finalizeOperation,
            encryptedDescriptor: nil, sharedDescriptor: nil
        ), generation: generation)
    }

    private func prepare(
        _ data: Data, metadata: EncryptedMediaMetadata, reservation: MediaUploadReservation
    ) async throws -> EncryptedMediaUploadStore.Prepared {
        guard let context = reservation.context, reservation.mediaAssetID == context.item.id else {
            throw ContentProtectionError.wrongContext
        }
        return try await store.prepare(data, metadata: metadata, context: context, encryption: client.encryption)
    }

    private func post(
        _ prepared: EncryptedMediaUploadStore.Prepared, reservation: MediaUploadReservation
    ) async throws -> String {
        guard let context = reservation.context, context.item == prepared.reference.item else {
            throw ContentProtectionError.wrongContext
        }
        try context.validate(using: client.encryption)
        try Task.checkCancellation()
        return try await client.upload(
            fromFile: prepared.url, contentType: EncryptedMedia.mimeType, to: reservation.requireUploadURL()
        )
    }

    private func finalize(
        _ upload: MediaUpload, reservation: MediaUploadReservation, storageID: String,
        reference: EncryptedMediaReference, operation: SyncClientOperation
    ) async throws -> UUID {
        guard let context = reservation.context, reference.item == context.item,
              reservation.mediaAssetID == reference.item.id else { throw ContentProtectionError.wrongContext }
        let encryption = client.encryption
        let generation = encryption.accessGeneration
        try context.validate(using: encryption)
        let sharedDescriptor: String?
        if upload.purpose == "profile_photo", try encryption.requireIdentity().epochID != nil {
            sharedDescriptor = try EncryptedMedia.transfer(reference, encryption: encryption)
        } else {
            sharedDescriptor = nil
        }
        let id = try await finalize(MediaFinalizeRequest(
            upload: upload, reservation: reservation, storageID: storageID,
            content: MediaUploadContent(byteSize: Int64(reference.byteSize), sha256Hex: reference.sha256),
            reserveOperationID: context.item.reserveOperationID, operation: operation,
            encryptedDescriptor: reference.encryptedDescriptor, sharedDescriptor: sharedDescriptor
        ), generation: generation)
        try context.validate(using: encryption)
        await store.finalized(context.item)
        return id
    }

    private func reserve(_ request: MediaReserveRequest) async throws -> MediaUploadReservation {
        let rows: [MediaUploadReservation] = try await client.mutation(
            "media:create_pending_media_upload", args: request
        )
        guard let reservation = rows.first else { throw MediaUploadError.reservationFailed }
        return reservation
    }

    // A dropped final response retries only the same signed request, never the file upload.
    private func finalize(_ request: MediaFinalizeRequest, generation: UInt64) async throws -> UUID {
        let encryption = client.encryption
        var pauses = [Duration.milliseconds(500), .milliseconds(1_500)].makeIterator()
        while true {
            try Task.checkCancellation()
            guard generation == encryption.accessGeneration else { throw ContentProtectionError.revoked }
            try request.validateAccess(using: encryption)
            do {
                return try await submitFinalization(request)
            } catch {
                guard PaeoniaConvexClient.isRetryableTransientError(error), let pause = pauses.next() else {
                    throw error
                }
                try await Task.sleep(for: pause)
            }
        }
    }

    private func submitFinalization(_ request: MediaFinalizeRequest) async throws -> UUID {
        let rows: [FinalizedMediaUploadResponse] = try await client.mutation(
            "media:finalize_media_upload", args: request
        )
        guard let row = rows.first, row.uploadStatus == "finalized",
              row.mediaAssetID == request.reservation.mediaAssetID else { throw MediaUploadError.finalizeFailed }
        return row.mediaAssetID
    }
}
