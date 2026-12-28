import Foundation

/// Saves one photo taken during a call, and its moving part when there is one. Returns the id of
/// the memory it is in, or nil when it did not save.
typealias CallPhotoSaver = @MainActor (_ photo: Data, _ motion: PreparedVideo?) async -> UUID?

extension MemoriesViewModel {
    /// Ask for it at the shutter. The photo and its clip take about two seconds to make, and the
    /// couple can end or the person can sign out meanwhile. The photo then isn't saved. Nil when
    /// nobody can save one.
    func callPhotoKeeper(callID: UUID) -> CallPhotoSaver? {
        guard let permission = savePermission() else { return nil }
        return { [self] photo, motion in
            await keepCallPhoto(photo, motion: motion, callID: callID, permission: permission)
        }
    }

    /// Saves a photo taken during a call in a memory on this phone and queues it like any memory, so
    /// it is never lost when the call ends or the app closes. Both partners' photos of a call go in
    /// one memory, titled "Video call" and dated today. Both phones use the same memory id for a
    /// call (`callMemoryID`), and the server adds a photo to the call's memory when the partner's
    /// phone made it first, or to an earlier call's memory when this call started within an hour of
    /// that one ending, such as a call back after a dropped call. Photos save one at a time, so two
    /// quick photos never make two memories.
    /// A photo with `motion` saves as a Live Photo, and the clip's file moves into the memory's
    /// outbox. Returns the memory's id, or nil when the photo did not save.
    private func keepCallPhoto(
        _ photo: Data, motion: PreparedVideo?, callID: UUID, permission: MemorySavePermission
    ) async -> UUID? {
        let previous = callPhotoSave
        let save = Task { () -> UUID? in
            _ = await previous?.value
            let item = Self.callPhotoItem(photo, motion: motion, permission: permission)
            guard let memoryID = await saveCallPhoto(item, callID: callID, permission: permission) else {
                MemoryDraftMedia.deleteVideoFiles(of: [item])
                return nil
            }
            return memoryID
        }
        callPhotoSave = save
        return await save.value
    }

    /// A clip that cannot move into the outbox is dropped, and the photo saves still, when it may.
    private static func callPhotoItem(
        _ photo: Data, motion: PreparedVideo?, permission: MemorySavePermission
    ) -> MemoryDraftMedia {
        guard let motion else { return MemoryDraftMedia(content: .photo(photo)) }
        let folder = MemoryDraftMedia.videoDirectoryURL()
        let destination = folder.appendingPathComponent(motion.fileURL.lastPathComponent)
        do {
            try LocalPrivacyWriteGuard.shared.write(ownerUserID: permission.userID, token: permission.token) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: motion.fileURL, to: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: motion.fileURL)
            return MemoryDraftMedia(content: .photo(photo))
        }
        let moved = PreparedVideo(
            fileURL: destination,
            width: motion.width,
            height: motion.height,
            durationMs: motion.durationMs,
            byteSize: motion.byteSize
        )
        return MemoryDraftMedia(content: .livePhoto(photo, motion: moved))
    }

    private func saveCallPhoto(
        _ item: MemoryDraftMedia, callID: UUID, permission: MemorySavePermission
    ) async -> UUID? {
        guard allows(permission) else { return nil }
        do {
            let target = try await callPhotoTarget(callID, userID: permission.userID)
            let memory: MemoryRecord? = if case let .existing(record) = target { record } else { nil }
            // Its own preparation, so a photo never touches the picks of a memory form that is open.
            let preparation = MemoryMediaPreparation(imageCache: mediaImageCache, operationProvider: operationProvider)
            guard let prepared = await preparation.prepare(
                [item],
                coupleID: memory?.snapshot.coupleID ?? permission.coupleID,
                ownerUserID: permission.userID,
                startingSortOrder: memory.map { ($0.snapshot.media.map(\.sortOrder).max() ?? 0) + 1 } ?? 0,
                token: permission.token
            ), allows(permission) else { return nil }
            let memoryID = try await queueCallPhoto(prepared, to: target, callID: callID, permission: permission)
            await load()
            // The photo waits behind a memory the server refused, such as one whose only photo was removed.
            if await resendRefused(memoryID, permission) { await load() }
            syncInBackground()
            return memoryID
        } catch {
            logFailure("Saving a photo from a call failed", error)
            return nil
        }
    }

    private enum CallPhotoTarget {
        case existing(MemoryRecord)
        case new(UUID)
    }

    /// The call's memory on this phone, or the id for a new one. The server may have joined it into
    /// an earlier call's memory, which then takes the photo. A memory of the call that was deleted
    /// keeps its id, so the photo then asks for a new id, and the server still adds it to the call's
    /// memory when the partner made another.
    private func callPhotoTarget(_ callID: UUID, userID: UUID) async throws -> CallPhotoTarget {
        let sharedID = Self.callMemoryID(callID)
        if let memory = try await storedVisibleRecord(joinedMemoryIDs[sharedID] ?? sharedID) {
            return .existing(memory)
        }
        let isTaken = try await memoryService.loadCachedMemory(ownerUserID: userID, memoryID: sharedID) != nil
        return .new(isTaken ? UUID() : sharedID)
    }

    private func queueCallPhoto(
        _ prepared: MemoryMediaPreparation.Prepared,
        to target: CallPhotoTarget,
        callID: UUID,
        permission: MemorySavePermission
    ) async throws -> UUID {
        switch target {
        case let .existing(memory):
            do {
                _ = try await memoryService.attachMemoryMedia(
                    ownerUserID: permission.userID,
                    memoryID: memory.snapshot.memoryID,
                    optimisticMedia: prepared.snapshots,
                    uploads: prepared.uploads,
                    callID: callID,
                    operation: operationProvider.makeOperation(),
                    privacyToken: permission.token
                )
            } catch let queued as QueuedMemoryCacheWriteFailure {
                // It waits to be sent and needs its clip, so it is saved. The memory shows it once it is sent.
                logFailure("Showing a photo from a call failed", queued)
            }
            return memory.snapshot.memoryID
        case let .new(memoryID):
            _ = try await memoryService.createMemory(
                ownerUserID: permission.userID,
                coupleID: permission.coupleID,
                memoryID: memoryID,
                title: String(localized: .memoriesCallPhotoTitle),
                memoryDate: MemoryTimeline.localDateString(for: Date()),
                noteBody: nil,
                optimisticMedia: prepared.snapshots,
                uploads: prepared.uploads,
                place: nil,
                visitID: nil,
                callID: callID,
                operation: operationProvider.makeOperation(),
                privacyToken: permission.token
            )
            return memoryID
        }
    }

    /// The same id on both partners' phones for the memory of a call.
    nonisolated static func callMemoryID(_ callID: UUID) -> UUID {
        UUID(hashing: "call-photos/\(callID.uuidString.lowercased())")
    }
}
