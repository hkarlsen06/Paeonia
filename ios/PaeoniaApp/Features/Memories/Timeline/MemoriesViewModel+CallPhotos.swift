import Foundation

extension MemoriesViewModel {
    /// Saves a photo taken during a call in a memory on this phone and queues it like any memory, so
    /// it is never lost when the call ends or the app closes. The call's first photo makes a memory
    /// of this person's, titled "Video call" and dated today, and each later photo of the same call
    /// joins it. Photos save one at a time, so two quick photos never make two memories. Returns
    /// the memory's id, or nil when the photo did not save.
    func keepCallPhoto(_ photo: Data, callID: UUID) async -> UUID? {
        let previous = callPhotoSave
        let save = Task {
            _ = await previous?.value
            return await saveCallPhoto(photo, callID: callID)
        }
        callPhotoSave = save
        return await save.value
    }

    private func saveCallPhoto(_ photo: Data, callID: UUID) async -> UUID? {
        guard let currentUserID, let coupleID else { return nil }
        do {
            var memory: MemoryRecord?
            if let memoryID = callPhotoMemoryIDs[callID] {
                memory = try await storedVisibleRecord(memoryID)
            }
            // Its own preparation, so a photo never touches the picks of a memory form that is open.
            let preparation = MemoryMediaPreparation(imageCache: mediaImageCache, operationProvider: operationProvider)
            guard let prepared = await preparation.prepare(
                MemoryDraftMedia.photos([photo]),
                coupleID: memory?.snapshot.coupleID ?? coupleID,
                ownerUserID: currentUserID,
                startingSortOrder: memory.map { ($0.snapshot.media.map(\.sortOrder).max() ?? 0) + 1 } ?? 0
            ) else { return nil }
            let memoryID = try await queueCallPhoto(prepared, into: memory, userID: currentUserID, coupleID: coupleID)
            callPhotoMemoryIDs[callID] = memoryID
            await load()
            syncInBackground()
            return memoryID
        } catch {
            logFailure("Saving a photo from a call failed", error)
            return nil
        }
    }

    /// Attaches the photo to the call's memory, or creates the memory when the call has none yet.
    private func queueCallPhoto(
        _ prepared: MemoryMediaPreparation.Prepared, into memory: MemoryRecord?, userID: UUID, coupleID: UUID
    ) async throws -> UUID {
        if let memory {
            _ = try await memoryService.attachMemoryMedia(
                ownerUserID: userID,
                memoryID: memory.snapshot.memoryID,
                optimisticMedia: prepared.snapshots,
                uploads: prepared.uploads,
                operation: operationProvider.makeOperation()
            )
            return memory.snapshot.memoryID
        }
        let memoryID = UUID()
        _ = try await memoryService.createMemory(
            ownerUserID: userID,
            coupleID: coupleID,
            memoryID: memoryID,
            title: String(localized: .memoriesCallPhotoTitle),
            memoryDate: MemoryTimeline.localDateString(for: Date()),
            noteBody: nil,
            optimisticMedia: prepared.snapshots,
            uploads: prepared.uploads,
            place: nil,
            visitID: nil,
            operation: operationProvider.makeOperation()
        )
        return memoryID
    }
}
