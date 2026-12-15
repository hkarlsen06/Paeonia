import Foundation

nonisolated struct GetMemoriesRequest: Encodable {
    let updatedAfter: Date?
    let cursorMemoryID: UUID?
    let limit: Int

    enum CodingKeys: String, CodingKey {
        case updatedAfter = "p_updated_after"
        case cursorMemoryID = "p_cursor_memory_id"
        case limit = "p_limit"
    }
}

nonisolated struct CreateMemoryRequest: Encodable {
    let memoryID: UUID
    let title: String
    let memoryDate: String
    let noteBody: String?
    let mediaAssetIDs: [UUID]
    let place: MemoryPlace?
    let visitID: UUID?
    let keepSeparate: Bool?
    let callID: UUID?
    let motionAssetIDs: [UUID]
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(payload: CreateMemoryOperationPayload, operation: SyncClientOperation) {
        memoryID = payload.memoryID
        title = payload.title
        memoryDate = payload.memoryDate
        noteBody = payload.noteBody
        mediaAssetIDs = payload.mediaAssetIDs
        place = payload.place
        visitID = payload.visitID
        // The service cannot count sealed characters or compare the two titles.
        let combined = VisitMemoryJoin.note(title: payload.title, body: payload.noteBody, joinedTitle: nil)
        let overflow = (combined?.unicodeScalars.count ?? 0) > MemoryDataService.noteCharacterLimit
        keepSeparate = payload.visitID != nil && (payload.joinedFrom != nil || overflow) ? true : nil
        callID = payload.callID
        motionAssetIDs = payload.uploads.compactMap(\.motionAssetID)
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case memoryID = "p_memory_id"
        case title = "p_title"
        case memoryDate = "p_memory_date"
        case noteBody = "p_note_body"
        case mediaAssetIDs = "p_media_asset_ids"
        case place = "p_place"
        case visitID = "p_visit_id"
        case keepSeparate = "p_keep_separate"
        case callID = "p_call_id"
        case motionAssetIDs = "p_motion_asset_ids"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(memoryID, forKey: .memoryID)
        try container.encode(title, forKey: .title)
        try container.encode(memoryDate, forKey: .memoryDate)
        try container.encode(noteBody, forKey: .noteBody)
        try container.encode(mediaAssetIDs, forKey: .mediaAssetIDs)
        try container.encode(place, forKey: .place)
        try container.encodeIfPresent(visitID, forKey: .visitID)
        try container.encodeIfPresent(keepSeparate, forKey: .keepSeparate)
        try container.encodeIfPresent(callID, forKey: .callID)
        if !motionAssetIDs.isEmpty {
            try container.encode(motionAssetIDs, forKey: .motionAssetIDs)
        }
        try container.encode(clientOperationID, forKey: .clientOperationID)
        try container.encode(clientID, forKey: .clientID)
        try container.encode(clientSequence, forKey: .clientSequence)
        try container.encode(localCreatedAt, forKey: .localCreatedAt)
    }
}

nonisolated struct UpdateMemoryRequest: Encodable {
    let photoDescriptions: [MemoryPhotoDescription]
    let memoryID: UUID
    let expectedRevision: Int
    let title: String
    let memoryDate: String
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(payload: UpdateMemoryOperationPayload, operation: SyncClientOperation) {
        photoDescriptions = payload.photoDescriptions
        memoryID = payload.memoryID
        expectedRevision = payload.expectedRevision
        title = payload.title
        memoryDate = payload.memoryDate
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case photoDescriptions = "p_photo_descriptions"
        case memoryID = "p_memory_id"
        case expectedRevision = "p_expected_revision"
        case title = "p_title"
        case memoryDate = "p_memory_date"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }
}

nonisolated struct SetMemoryPlaceRequest: Encodable {
    let memoryID: UUID
    let place: MemoryPlace?
    let onlyIfAbsent: Bool?
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(payload: SetMemoryPlaceOperationPayload, operation: SyncClientOperation) {
        memoryID = payload.memoryID
        place = payload.place
        onlyIfAbsent = payload.onlyIfAbsent
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case memoryID = "p_memory_id"
        case place = "p_place"
        case onlyIfAbsent = "p_only_if_absent"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }

    // Sends null to clear the place, which the synthesized encoder would leave out.
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(memoryID, forKey: .memoryID)
        try container.encode(place, forKey: .place)
        try container.encodeIfPresent(onlyIfAbsent, forKey: .onlyIfAbsent)
        try container.encode(clientOperationID, forKey: .clientOperationID)
        try container.encode(clientID, forKey: .clientID)
        try container.encode(clientSequence, forKey: .clientSequence)
        try container.encode(localCreatedAt, forKey: .localCreatedAt)
    }
}

nonisolated struct HideMemoryRequest: Encodable {
    let memoryID: UUID
    let expectedRevision: Int
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(payload: HideMemoryOperationPayload, operation: SyncClientOperation) {
        memoryID = payload.memoryID
        expectedRevision = payload.expectedRevision
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case memoryID = "p_memory_id"
        case expectedRevision = "p_expected_revision"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }
}

nonisolated struct DeleteMemoryNoteRequest: Encodable {
    let payload: DeleteMemoryNoteOperationPayload
    let operation: ClientOperationFields

    enum CodingKeys: String, CodingKey {
        case memoryID = "p_memory_id"
        case expectedRevision = "p_expected_revision"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(payload.memoryID, forKey: .memoryID)
        try container.encode(payload.expectedRevision, forKey: .expectedRevision)
        try operation.encode(to: encoder)
    }
}

nonisolated struct UpsertMemoryNoteRequest: Encodable {
    let memoryID: UUID
    let expectedRevision: Int?
    let body: String
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(payload: UpsertMemoryNoteOperationPayload, operation: SyncClientOperation) {
        memoryID = payload.memoryID
        expectedRevision = payload.expectedRevision
        body = payload.body
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case memoryID = "p_memory_id"
        case expectedRevision = "p_expected_revision"
        case body = "p_body"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(memoryID, forKey: .memoryID)
        try container.encode(expectedRevision, forKey: .expectedRevision)
        try container.encode(body, forKey: .body)
        try container.encode(clientOperationID, forKey: .clientOperationID)
        try container.encode(clientID, forKey: .clientID)
        try container.encode(clientSequence, forKey: .clientSequence)
        try container.encode(localCreatedAt, forKey: .localCreatedAt)
    }
}

nonisolated struct AttachMemoryMediaRequest: Encodable {
    let memoryID: UUID
    let mediaAssetIDs: [UUID]
    let motionAssetIDs: [UUID]
    let callID: UUID?
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(payload: AttachMemoryMediaOperationPayload, operation: SyncClientOperation) {
        memoryID = payload.memoryID
        mediaAssetIDs = payload.mediaAssetIDs
        motionAssetIDs = payload.uploads.compactMap(\.motionAssetID)
        callID = payload.callID
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case memoryID = "p_memory_id"
        case mediaAssetIDs = "p_media_asset_ids"
        case motionAssetIDs = "p_motion_asset_ids"
        case callID = "p_call_id"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(memoryID, forKey: .memoryID)
        try container.encode(mediaAssetIDs, forKey: .mediaAssetIDs)
        if !motionAssetIDs.isEmpty {
            try container.encode(motionAssetIDs, forKey: .motionAssetIDs)
        }
        if let callID {
            try container.encode(callID, forKey: .callID)
        }
        try container.encode(clientOperationID, forKey: .clientOperationID)
        try container.encode(clientID, forKey: .clientID)
        try container.encode(clientSequence, forKey: .clientSequence)
        try container.encode(localCreatedAt, forKey: .localCreatedAt)
    }
}

nonisolated struct RemoveMemoryMediaRequest: Encodable {
    let memoryMediaID: UUID
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(payload: RemoveMemoryMediaOperationPayload, operation: SyncClientOperation) {
        memoryMediaID = payload.memoryMediaID
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case memoryMediaID = "p_memory_media_id"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }
}
