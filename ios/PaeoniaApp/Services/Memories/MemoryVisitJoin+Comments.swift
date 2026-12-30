import Foundation

extension MemoryPendingOperationRefresh {
    /// Versions up to 1.1 stored this with a comment that moved, so it can't change.
    private nonisolated static let movedReason = "The comment moved to the memory its visit memory joined"

    /// Comments the person wrote in the waiting memory's chat go to the joined memory's chat as
    /// theirs, with the same text, photos, voice and time. The server never had the waiting memory,
    /// so it would refuse them there. It adds them to the joined memory's chat if it has one.
    ///
    /// A comment that the person took back stays behind. Its deletion knows it by its own operation, and ends it
    /// there. When it was the one to make the chat, the next one that moves does that.
    nonisolated static func moveComments(
        from waitingID: UUID,
        to joinedID: UUID,
        owner: UUID,
        pendingStore: any PendingSyncOperationPersisting
    ) async throws {
        var lacksItsFirst = false
        for kind in commentKinds {
            for queued in try await pendingStore.inFlightOperations(ownerUserID: owner, kind: kind) {
                // The person can take one back while the others move.
                guard let comment = try await pendingStore.current(queued), let data = comment.requestData,
                      var moved = try movedComment(data, kind: kind, from: waitingID, to: joinedID)
                else { continue }
                guard try await pendingStore.deletions(of: comment).isEmpty else {
                    lacksItsFirst = lacksItsFirst || kind == .createChatThreadWithMessage
                    continue
                }
                var kind = kind
                if kind == .createChatThreadWithMessage {
                    lacksItsFirst = false
                } else if lacksItsFirst,
                          let message = try? JSONDecoder().decode(SendChatMessagePayload.self, from: moved),
                          let first = CreateChatThreadPayload(startingWith: message) {
                    (kind, moved) = (.createChatThreadWithMessage, try JSONEncoder().encode(first))
                    lacksItsFirst = false
                }
                try await pendingStore.enqueue(PendingSyncOperationRequest(
                    ownerUserID: owner,
                    operation: movedOperation(comment.operation, to: joinedID),
                    operationKind: kind,
                    idempotencyScope: "thread-chat:\(joinedID.uuidString.lowercased())",
                    requestData: moved
                ))
                try await pendingStore.markTerminalFailure(
                    clientOperationID: comment.operation.id,
                    errorDescription: movedReason,
                    at: Date()
                )
            }
        }
    }

    /// The person deleted the waiting memory, so its comments end here. A join that was cut short can have moved some
    /// of them already. Versions up to 1.1 may have sent those, so they are taken back like any message after a try
    /// (`ThreadChatWithdrawal`). One that the person took back before that ends by itself.
    nonisolated static func endComments(
        on waitingID: UUID, movingTo joinedID: UUID, after create: PendingSyncOperationSnapshot,
        pendingStore: any PendingSyncOperationPersisting
    ) async throws {
        let owner = create.ownerUserID
        let comments = try await comments(on: [waitingID], owner: owner, in: pendingStore)
        let inLine = try await queuedComments(owner, in: pendingStore).map(\.operation.id)
        for (comment, payload) in comments {
            let copy = movedOperation(comment.operation, to: joinedID)
            if comment.status == .failedTerminal || inLine.contains(copy.id) {
                try await pendingStore.enqueue(PendingSyncOperationRequest(
                    ownerUserID: owner,
                    operation: VisitMemoryJoin.stableOperation("comment:\(copy.id)", after: create.operation, order: 0),
                    operationKind: .deleteThreadMessage,
                    idempotencyScope: "thread-message:\(copy.id.encryptionID)",
                    requestData: try JSONEncoder().encode(DeleteChatMessagePayload(
                        subjectID: joinedID, target: .sentBy(operationID: copy.id),
                        sentMessageID: payload.messageID(sentBy: copy)
                    )),
                    coupleID: payload.coupleID
                ))
            }
            guard comment.status != .failedTerminal, try await pendingStore.deletions(of: comment).isEmpty
            else { continue }
            try await pendingStore.markTerminalFailure(
                clientOperationID: comment.operation.id, errorDescription: joinedReason, at: Date()
            )
            ThreadChatMediaFiles.delete(payload.attachments?.pendingAttachments ?? [])
        }
    }

    /// Whether a join that was cut short moved this comment here from one of `memories`, which still waits. The join
    /// runs again, and the person may have deleted that memory by then.
    nonisolated static func isMoved(
        _ comment: PendingSyncOperationSnapshot, to joinedID: UUID, from memories: Set<UUID>,
        in store: any PendingSyncOperationPersisting
    ) async throws -> Bool {
        try await comments(on: memories, owner: comment.ownerUserID, in: store).contains {
            movedOperation($0.comment.operation, to: joinedID).id == comment.operation.id
        }
    }

    /// The comments on these memories that wait, and those that a join ended here when it moved them.
    private nonisolated static func comments(
        on memories: Set<UUID>, owner: UUID, in store: any PendingSyncOperationPersisting
    ) async throws -> [(comment: PendingSyncOperationSnapshot, payload: any ChatMessagePayload)] {
        var writes = try await queuedComments(owner, in: store)
        for kind in commentKinds {
            writes += try await store.givenUpOperations(ownerUserID: owner, kind: kind)
                .filter { $0.lastError == movedReason }
        }
        return writes.compactMap { write in
            let data = write.requestData ?? Data()
            let payload: (any ChatMessagePayload)? = write.operationKind == .createChatThreadWithMessage
                ? try? JSONDecoder().decode(CreateChatThreadPayload.self, from: data)
                : try? JSONDecoder().decode(SendChatMessagePayload.self, from: data)
            guard let payload, case let .memory(id) = payload.subject, memories.contains(id) else { return nil }
            return (write, payload)
        }
    }

    private nonisolated static func queuedComments(
        _ owner: UUID, in store: any PendingSyncOperationPersisting
    ) async throws -> [PendingSyncOperationSnapshot] {
        var queued: [PendingSyncOperationSnapshot] = []
        for kind in commentKinds { queued += try await store.inFlightOperations(ownerUserID: owner, kind: kind) }
        return queued
    }

    private nonisolated static let commentKinds: [SyncPendingOperationKind] = [
        .createChatThreadWithMessage, .sendThreadMessage
    ]

    private nonisolated static func movedComment(
        _ data: Data,
        kind: SyncPendingOperationKind,
        from waitingID: UUID,
        to joinedID: UUID
    ) throws -> Data? {
        let joined = ThreadChatSubject.memory(joinedID)
        if kind == .createChatThreadWithMessage {
            guard let payload = try? JSONDecoder().decode(CreateChatThreadPayload.self, from: data),
                  payload.subject == .memory(waitingID) else { return nil }
            return try JSONEncoder().encode(CreateChatThreadPayload(
                subject: joined, coupleID: payload.coupleID, body: payload.body, voice: payload.voice,
                attachments: payload.attachments, replyToAnswerID: payload.replyToAnswerID,
                replyToGameResultSource: payload.replyToGameResultSource, viewOnce: payload.viewOnce
            ))
        }
        guard let payload = try? JSONDecoder().decode(SendChatMessagePayload.self, from: data),
              payload.subject == .memory(waitingID) else { return nil }
        return try JSONEncoder().encode(SendChatMessagePayload(
            subject: joined, coupleID: payload.coupleID, threadID: payload.threadID, body: payload.body,
            voice: payload.voice, attachments: payload.attachments, replyTo: payload.replyTo,
            viewOnce: payload.viewOnce
        ))
    }

    /// The same comment, keyed to the joined memory, so a join that runs again moves it once.
    private nonisolated static func movedOperation(_ original: SyncClientOperation, to joinedID: UUID)
        -> SyncClientOperation {
        SyncClientOperation(
            id: UUID(hashing: "\(original.id.uuidString)/to/\(joinedID.uuidString)"),
            clientID: original.clientID,
            clientSequence: original.clientSequence,
            localCreatedAt: original.localCreatedAt
        )
    }
}
