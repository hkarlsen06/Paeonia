import Foundation

protocol MemoryGateway: Actor {
    /// Nil when the server doesn't have the memory.
    func loadMemory(id: UUID) async throws -> MemoryRemoteRow?
    func createMemory(
        _ payload: CreateMemoryOperationPayload,
        operation: SyncClientOperation
    ) async throws -> UUID
    func updateMemory(
        _ payload: UpdateMemoryOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryRevisionResponse?
    func setMemoryPlace(
        _ payload: SetMemoryPlaceOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryRevisionResponse?
    func hideMemory(
        _ payload: HideMemoryOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryRevisionResponse?
    func upsertMemoryNote(
        _ payload: UpsertMemoryNoteOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryNoteRevisionResponse?
    func deleteMemoryNote(
        _ payload: DeleteMemoryNoteOperationPayload,
        operation: SyncClientOperation
    ) async throws
    func attachMemoryMedia(
        _ payload: AttachMemoryMediaOperationPayload,
        operation: SyncClientOperation
    ) async throws -> [UUID]
    func removeMemoryMedia(
        _ payload: RemoveMemoryMediaOperationPayload,
        operation: SyncClientOperation
    ) async throws -> UUID
    /// Uses up the ID of a new memory's operation without making the memory, so a try that arrives late is refused.
    /// Throws `PaeoniaConvexError.operationTaken` when the memory got there first.
    func useUp(_ create: SyncClientOperation) async throws
}

actor LiveMemoryGateway: MemoryGateway {
    private let client: PaeoniaConvexClient
    private let isSignedIn: PaeoniaSignedInCheck

    init(client: PaeoniaConvexClient, isSignedIn: @escaping PaeoniaSignedInCheck = PaeoniaSignedIn.live) {
        self.client = client
        self.isSignedIn = isSignedIn
    }

    func loadMemory(id: UUID) async throws -> MemoryRemoteRow? {
        let row: MemoryRemoteRow? = try await client.query(
            "memories:get_memory",
            args: ["p_memory_id": id.uuidString.lowercased()]
        )
        guard row == nil || row?.memoryID == id else { throw ContentProtectionError.wrongContext }
        return row
    }

    /// The server takes an operation ID once, whatever the kind. It refuses to delete a memory that it doesn't have,
    /// and then the ID stays free. Deleting a chat message that never was changes nothing, and takes the ID.
    func useUp(_ create: SyncClientOperation) async throws {
        try await PaeoniaSignedIn.require(isSignedIn)
        try await client.mutation(
            "threads:delete_thread_message",
            args: DeleteThreadMessageRequest(messageID: create.id, operation: ClientOperationFields(create))
        )
    }

    func createMemory(
        _ payload: CreateMemoryOperationPayload,
        operation: SyncClientOperation
    ) async throws -> UUID {
        try await PaeoniaSignedIn.require(isSignedIn)

        return try await client.mutation(
            "memories:create_memory",
            args: CreateMemoryRequest(payload: payload, operation: operation)
        )
    }

    func updateMemory(
        _ payload: UpdateMemoryOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryRevisionResponse? {
        try await PaeoniaSignedIn.require(isSignedIn)

        let rows: [MemoryRevisionResponse] = try await client.mutation(
            "memories:update_memory",
            args: UpdateMemoryRequest(payload: payload, operation: operation)
        )
        return rows.first
    }

    func setMemoryPlace(
        _ payload: SetMemoryPlaceOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryRevisionResponse? {
        try await PaeoniaSignedIn.require(isSignedIn)

        let rows: [MemoryRevisionResponse] = try await client.mutation(
            "memories:set_memory_place",
            args: SetMemoryPlaceRequest(payload: payload, operation: operation)
        )
        return rows.first
    }

    func hideMemory(
        _ payload: HideMemoryOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryRevisionResponse? {
        try await PaeoniaSignedIn.require(isSignedIn)

        let rows: [MemoryRevisionResponse] = try await client.mutation(
            "memories:hide_memory",
            args: HideMemoryRequest(payload: payload, operation: operation)
        )
        return rows.first
    }

    func upsertMemoryNote(
        _ payload: UpsertMemoryNoteOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryNoteRevisionResponse? {
        try await PaeoniaSignedIn.require(isSignedIn)

        let rows: [MemoryNoteRevisionResponse] = try await client.mutation(
            "memories:upsert_memory_note",
            args: UpsertMemoryNoteRequest(payload: payload, operation: operation)
        )
        return rows.first
    }

    func deleteMemoryNote(
        _ payload: DeleteMemoryNoteOperationPayload,
        operation: SyncClientOperation
    ) async throws {
        try await PaeoniaSignedIn.require(isSignedIn)

        try await client.mutation(
            "memories:delete_memory_note",
            args: DeleteMemoryNoteRequest(payload: payload, operation: ClientOperationFields(operation))
        )
    }

    func attachMemoryMedia(
        _ payload: AttachMemoryMediaOperationPayload,
        operation: SyncClientOperation
    ) async throws -> [UUID] {
        try await PaeoniaSignedIn.require(isSignedIn)

        return try await client.mutation(
            "memories:attach_memory_media",
            args: AttachMemoryMediaRequest(payload: payload, operation: operation)
        )
    }

    func removeMemoryMedia(
        _ payload: RemoveMemoryMediaOperationPayload,
        operation: SyncClientOperation
    ) async throws -> UUID {
        try await PaeoniaSignedIn.require(isSignedIn)

        return try await client.mutation(
            "memories:remove_memory_media",
            args: RemoveMemoryMediaRequest(payload: payload, operation: operation)
        )
    }
}
