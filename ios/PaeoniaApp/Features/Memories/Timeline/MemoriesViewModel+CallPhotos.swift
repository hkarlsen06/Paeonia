import Foundation

extension MemoriesViewModel {
    /// Saves a photo taken during a call in a memory on this phone and queues it like any memory, so
    /// it is never lost when the call ends or the app closes. Both partners' photos of a call go in
    /// one memory, titled "Video call" and dated today. Both phones use the same memory id for a
    /// call (`callMemoryID`), and the server adds a photo to the call's memory when the partner's
    /// phone made it first. Photos save one at a time, so two quick photos never make two memories.
    /// Returns the memory's id, or nil when the photo did not save.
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
            let target = try await callPhotoTarget(callID, userID: currentUserID)
            let memory: MemoryRecord? = if case let .existing(record) = target { record } else { nil }
            // Its own preparation, so a photo never touches the picks of a memory form that is open.
            let preparation = MemoryMediaPreparation(imageCache: mediaImageCache, operationProvider: operationProvider)
            guard let prepared = await preparation.prepare(
                MemoryDraftMedia.photos([photo]),
                coupleID: memory?.snapshot.coupleID ?? coupleID,
                ownerUserID: currentUserID,
                startingSortOrder: memory.map { ($0.snapshot.media.map(\.sortOrder).max() ?? 0) + 1 } ?? 0
            ) else { return nil }
            let memoryID = try await queueCallPhoto(
                prepared, to: target, callID: callID, userID: currentUserID, coupleID: coupleID
            )
            await load()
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

    /// The call's memory on this phone, or the id for a new one. A memory of the call that was
    /// deleted keeps its id, so the photo then asks for a new id, and the server still adds it to
    /// the call's memory when the partner made another.
    private func callPhotoTarget(_ callID: UUID, userID: UUID) async throws -> CallPhotoTarget {
        let sharedID = Self.callMemoryID(callID)
        if let memory = try await storedVisibleRecord(sharedID) { return .existing(memory) }
        let isTaken = try await memoryService.loadCachedMemory(ownerUserID: userID, memoryID: sharedID) != nil
        return .new(isTaken ? UUID() : sharedID)
    }

    private func queueCallPhoto(
        _ prepared: MemoryMediaPreparation.Prepared,
        to target: CallPhotoTarget,
        callID: UUID,
        userID: UUID,
        coupleID: UUID
    ) async throws -> UUID {
        switch target {
        case let .existing(memory):
            _ = try await memoryService.attachMemoryMedia(
                ownerUserID: userID,
                memoryID: memory.snapshot.memoryID,
                optimisticMedia: prepared.snapshots,
                uploads: prepared.uploads,
                operation: operationProvider.makeOperation()
            )
            return memory.snapshot.memoryID
        case let .new(memoryID):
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
                callID: callID,
                operation: operationProvider.makeOperation()
            )
            return memoryID
        }
    }

    /// The same id on both partners' phones for the memory of a call.
    nonisolated static func callMemoryID(_ callID: UUID) -> UUID {
        UUID(hashing: "call-photos/\(callID.uuidString.lowercased())")
    }
}
