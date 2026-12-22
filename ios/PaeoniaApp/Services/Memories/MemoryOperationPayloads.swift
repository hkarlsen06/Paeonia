import Foundation

nonisolated struct CreateMemoryOperationPayload: Codable, Equatable, Sendable {
    let memoryID: UUID
    let coupleID: UUID
    let title: String
    let memoryDate: String
    let noteBody: String?
    let mediaAssetIDs: [UUID]
    let optimisticMedia: [MemoryMediaSnapshot]
    let place: MemoryPlace?
    /// The visit the memory is for. The server may add it to the memory the partner already
    /// made for that visit, and then answers with that memory's id.
    var visitID: UUID?
    /// The call whose photos the memory holds. Both partners' phones ask for the same memory
    /// id for a call, and the server adds the photos to the call's memory when it has one.
    var callID: UUID?
    /// A late edit that cannot safely be added to an already joined memory.
    var joinedFrom: UUID?
    /// The photos and videos saved on this phone, sent before the memory.
    var uploads: [MemoryQueuedUpload] = []

    /// The same memory without the photos the person removed after they queued it. The server
    /// refuses a memory with no photo and no note, so one that would end up empty stays whole,
    /// and the queued removals follow it.
    func without(_ removed: Set<UUID>) -> Self {
        let kept = optimisticMedia.filter { !removed.contains($0.memoryMediaID) }
        guard kept.count < optimisticMedia.count, !kept.isEmpty || noteBody != nil else { return self }
        return Self(
            memoryID: memoryID, coupleID: coupleID, title: title, memoryDate: memoryDate, noteBody: noteBody,
            mediaAssetIDs: kept.map(\.mediaAssetID), optimisticMedia: kept, place: place, visitID: visitID,
            callID: callID, joinedFrom: joinedFrom, uploads: uploads.filter { !removed.contains($0.memoryMediaID) }
        )
    }
}

nonisolated struct MemoryPhotoDescription: Codable, Equatable, Sendable {
    let mediaAssetID: UUID
    let text: String

    enum CodingKeys: String, CodingKey {
        case mediaAssetID = "media_asset_id"
        case text
    }
}

nonisolated struct UpdateMemoryOperationPayload: Codable, Equatable, Sendable {
    let memoryID: UUID
    let expectedRevision: Int
    let title: String
    let memoryDate: String
    /// The title and date this edit started from. When the partner changed the memory
    /// in the meantime, the sync handler keeps their change for any field this edit
    /// left alone. A nil title means the memory had none.
    let baseTitle: String?
    let baseMemoryDate: String
    var photoDescriptions: [MemoryPhotoDescription] = []
}

/// A visit join can fill an empty place. A normal edit sets or clears it.
nonisolated struct SetMemoryPlaceOperationPayload: Codable, Equatable, Sendable {
    let memoryID: UUID
    let place: MemoryPlace?
    var onlyIfAbsent: Bool?
}

nonisolated struct HideMemoryOperationPayload: Codable, Equatable, Sendable {
    let memoryID: UUID
    let expectedRevision: Int
}

nonisolated struct UpsertMemoryNoteOperationPayload: Codable, Equatable, Sendable {
    let memoryID: UUID
    let expectedRevision: Int?
    let body: String
    /// Local only. A conflict on a joined contribution must leave the newer note intact.
    var joinedWriting: CreateMemoryOperationPayload?
}

nonisolated struct DeleteMemoryNoteOperationPayload: Codable, Equatable, Sendable {
    let memoryID: UUID
    let expectedRevision: Int
}

nonisolated struct AttachMemoryMediaOperationPayload: Codable, Equatable, Sendable {
    let memoryID: UUID
    let mediaAssetIDs: [UUID]
    let optimisticMedia: [MemoryMediaSnapshot]
    /// The call during which these photos were taken, if any.
    var callID: UUID?
    /// The photos and videos saved on this phone, sent before they are attached.
    var uploads: [MemoryQueuedUpload] = []

    /// The same write without the photos the person removed after they queued it.
    func without(_ removed: Set<UUID>) -> Self {
        let kept = optimisticMedia.filter { !removed.contains($0.memoryMediaID) }
        guard kept.count < optimisticMedia.count else { return self }
        return Self(
            memoryID: memoryID, mediaAssetIDs: kept.map(\.mediaAssetID), optimisticMedia: kept, callID: callID,
            uploads: uploads.filter { !removed.contains($0.memoryMediaID) }
        )
    }
}

nonisolated struct RemoveMemoryMediaOperationPayload: Codable, Equatable, Sendable {
    let memoryID: UUID
    let memoryMediaID: UUID
}
