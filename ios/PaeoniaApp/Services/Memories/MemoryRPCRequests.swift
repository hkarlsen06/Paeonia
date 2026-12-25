import Foundation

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
    let operation: ClientOperationFields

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
        self.operation = ClientOperationFields(operation)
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
        try operation.encode(to: encoder)
    }
}

nonisolated struct UpdateMemoryRequest: Encodable {
    let photoDescriptions: [MemoryPhotoDescription]
    let memoryID: UUID
    let expectedRevision: Int
    let title: String
    let memoryDate: String
    let operation: ClientOperationFields

    init(payload: UpdateMemoryOperationPayload, operation: SyncClientOperation) {
        photoDescriptions = payload.photoDescriptions
        memoryID = payload.memoryID
        expectedRevision = payload.expectedRevision
        title = payload.title
        memoryDate = payload.memoryDate
        self.operation = ClientOperationFields(operation)
    }

    enum CodingKeys: String, CodingKey {
        case photoDescriptions = "p_photo_descriptions"
        case memoryID = "p_memory_id"
        case expectedRevision = "p_expected_revision"
        case title = "p_title"
        case memoryDate = "p_memory_date"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(photoDescriptions, forKey: .photoDescriptions)
        try container.encode(memoryID, forKey: .memoryID)
        try container.encode(expectedRevision, forKey: .expectedRevision)
        try container.encode(title, forKey: .title)
        try container.encode(memoryDate, forKey: .memoryDate)
        try operation.encode(to: encoder)
    }
}

nonisolated struct SetMemoryPlaceRequest: Encodable {
    let memoryID: UUID
    let place: MemoryPlace?
    let onlyIfAbsent: Bool?
    let operation: ClientOperationFields

    init(payload: SetMemoryPlaceOperationPayload, operation: SyncClientOperation) {
        memoryID = payload.memoryID
        place = payload.place
        onlyIfAbsent = payload.onlyIfAbsent
        self.operation = ClientOperationFields(operation)
    }

    enum CodingKeys: String, CodingKey {
        case memoryID = "p_memory_id"
        case place = "p_place"
        case onlyIfAbsent = "p_only_if_absent"
    }

    // Sends null to clear the place, which the synthesized encoder would leave out.
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(memoryID, forKey: .memoryID)
        try container.encode(place, forKey: .place)
        try container.encodeIfPresent(onlyIfAbsent, forKey: .onlyIfAbsent)
        try operation.encode(to: encoder)
    }
}

nonisolated struct HideMemoryRequest: Encodable {
    let memoryID: UUID
    let expectedRevision: Int
    let operation: ClientOperationFields

    init(payload: HideMemoryOperationPayload, operation: SyncClientOperation) {
        memoryID = payload.memoryID
        expectedRevision = payload.expectedRevision
        self.operation = ClientOperationFields(operation)
    }

    enum CodingKeys: String, CodingKey {
        case memoryID = "p_memory_id"
        case expectedRevision = "p_expected_revision"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(memoryID, forKey: .memoryID)
        try container.encode(expectedRevision, forKey: .expectedRevision)
        try operation.encode(to: encoder)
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
    let operation: ClientOperationFields

    init(payload: UpsertMemoryNoteOperationPayload, operation: SyncClientOperation) {
        memoryID = payload.memoryID
        expectedRevision = payload.expectedRevision
        body = payload.body
        self.operation = ClientOperationFields(operation)
    }

    enum CodingKeys: String, CodingKey {
        case memoryID = "p_memory_id"
        case expectedRevision = "p_expected_revision"
        case body = "p_body"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(memoryID, forKey: .memoryID)
        try container.encode(expectedRevision, forKey: .expectedRevision)
        try container.encode(body, forKey: .body)
        try operation.encode(to: encoder)
    }
}

nonisolated struct AttachMemoryMediaRequest: Encodable {
    let memoryID: UUID
    let mediaAssetIDs: [UUID]
    let motionAssetIDs: [UUID]
    let callID: UUID?
    let operation: ClientOperationFields

    init(payload: AttachMemoryMediaOperationPayload, operation: SyncClientOperation) {
        memoryID = payload.memoryID
        mediaAssetIDs = payload.mediaAssetIDs
        motionAssetIDs = payload.uploads.compactMap(\.motionAssetID)
        callID = payload.callID
        self.operation = ClientOperationFields(operation)
    }

    enum CodingKeys: String, CodingKey {
        case memoryID = "p_memory_id"
        case mediaAssetIDs = "p_media_asset_ids"
        case motionAssetIDs = "p_motion_asset_ids"
        case callID = "p_call_id"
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
        try operation.encode(to: encoder)
    }
}

nonisolated struct RemoveMemoryMediaRequest: Encodable {
    let memoryMediaID: UUID
    let operation: ClientOperationFields

    init(payload: RemoveMemoryMediaOperationPayload, operation: SyncClientOperation) {
        memoryMediaID = payload.memoryMediaID
        self.operation = ClientOperationFields(operation)
    }

    enum CodingKeys: String, CodingKey {
        case memoryMediaID = "p_memory_media_id"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(memoryMediaID, forKey: .memoryMediaID)
        try operation.encode(to: encoder)
    }
}
