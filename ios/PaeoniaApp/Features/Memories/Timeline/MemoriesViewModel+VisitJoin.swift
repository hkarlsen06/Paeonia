import Foundation

extension MemoriesViewModel {
    /// The memories that left this phone because the server joined them into another: the
    /// partner's memory of the same visit, or the memory of an earlier call that a call back keeps.
    /// A screen or a call's notice that names the left memory then shows the joined one.
    func joinedMemories(
        leaving previous: [MemoryRecord],
        for records: [MemoryRecord],
        ownerUserID: UUID
    ) async -> [UUID: UUID] {
        let shown = Set(records.map(\.snapshot.memoryID))
        var joins: [UUID: UUID] = [:]
        for left in previous where !shown.contains(left.snapshot.memoryID) {
            guard let joined = Self.memory(joinedBy: left.snapshot, in: records),
                  await isNotStored(left.snapshot.memoryID, ownerUserID: ownerUserID)
            else { continue }
            joins[left.snapshot.memoryID] = joined.snapshot.memoryID
        }
        return joins
    }

    /// A visit's memory is the oldest one of that visit. Any other joined memory keeps the left
    /// one's photos under their own ids, so it is the one that shows them.
    private static func memory(joinedBy left: MemorySnapshot, in records: [MemoryRecord]) -> MemoryRecord? {
        if let visitID = left.visitID {
            return records.filter { $0.snapshot.visitID == visitID }
                .min { $0.snapshot.createdAt < $1.snapshot.createdAt }
        }
        let photos = Set(left.media.map(\.memoryMediaID))
        guard !photos.isEmpty else { return nil }
        return records.first { record in record.snapshot.media.contains { photos.contains($0.memoryMediaID) } }
    }

    private func isNotStored(_ memoryID: UUID, ownerUserID: UUID) async -> Bool {
        do {
            return try await memoryService.loadCachedMemory(ownerUserID: ownerUserID, memoryID: memoryID) == nil
        } catch {
            return false
        }
    }

    /// Says the memory was deleted only when it did not join another memory. When it joined,
    /// `joinedNotice` says what happened instead, for the kind of join, if the screen does not already.
    func noticeRemovalUnlessJoined(
        _ memoryID: UUID, joinedNotice: ((MemoryJoinKind) -> MemoriesNotice)? = nil
    ) async {
        await load()
        if let joined = record(for: memoryID) {
            if let joinedNotice { notice = joinedNotice(MemoryJoinKind(visitID: joined.snapshot.visitID)) }
        } else {
            notice = .memoryRemoved
        }
    }

    /// The person confirmed deleting `waiting`, which had joined `joined` meanwhile. Their photos
    /// from it leave the joined memory, and for a visit their note too, which came with the join.
    /// A call's join brought no note, so their note there is from before and stays. Nothing of the
    /// partner's is touched.
    func takeTheirPart(of waiting: MemoryRecord, off joined: MemoryRecord) async {
        let kind = MemoryJoinKind(visitID: waiting.snapshot.visitID)
        guard let currentUserID else { return }
        let theirs = Set(waiting.snapshot.media.filter { $0.ownerUserID == currentUserID }.map(\.memoryMediaID))
        do {
            for media in joined.snapshot.media
            where media.isVisible && media.ownerUserID == currentUserID && theirs.contains(media.memoryMediaID) {
                _ = try await memoryService.removeMemoryMedia(
                    ownerUserID: currentUserID, memoryID: joined.snapshot.memoryID,
                    memoryMediaID: media.memoryMediaID, operation: operationProvider.makeOperation()
                )
            }
            if kind == .visit {
                _ = try await memoryService.deleteOwnNote(
                    ownerUserID: currentUserID, memoryID: joined.snapshot.memoryID,
                    operation: operationProvider.makeOperation()
                )
            }
        } catch {
            report("Taking their part off a joined memory failed", error, notice: .deleteFailed)
            await load()
            return
        }
        PaeoniaHaptics.destructiveActionConfirmed()
        notice = .ownPartRemovedAfterJoin(kind)
        await load()
        syncInBackground()
    }
}
