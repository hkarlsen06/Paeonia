import Foundation
import Testing
@testable import PaeoniaApp

/// What else the join moves to the joined memory: comments written in the waiting memory's chat,
/// and the person's changes after the app ended in the middle of a join.
extension MemoryVisitJoinTests {
    @Test func commentsWrittenOnTheWaitingMemoryMoveToTheJoinedMemorysChatAsTheirs() async throws {
        let phone = try await phoneWithWaitingMemory()
        try await queueComment(
            CreateChatThreadPayload(subject: .memory(waitingID), coupleID: coupleID, body: "Miss you already"),
            .createChatThreadWithMessage, on: phone
        )
        try await queueComment(
            SendChatMessagePayload(
                subject: .memory(waitingID), coupleID: coupleID, threadID: nil, body: "Same flight next time?"
            ),
            .sendThreadMessage, on: phone
        )
        let create = try #require(try await phone.queued(.createMemory).first)

        _ = try await phone.createHandler.send(create, context: phone.context)

        let threads = try await phone.queued(.createChatThreadWithMessage)
        let sends = try await phone.queued(.sendThreadMessage)
        let decoder = JSONDecoder()
        let first = try threads.map { try decoder.decode(CreateChatThreadPayload.self, from: $0.requestData ?? Data()) }
        let later = try sends.map { try decoder.decode(SendChatMessagePayload.self, from: $0.requestData ?? Data()) }
        #expect(first.map(\.subject) == [.memory(joinedID)])
        #expect(first.map(\.body) == ["Miss you already"])
        #expect(later.map(\.subject) == [.memory(joinedID)])
        #expect(later.map(\.body) == ["Same flight next time?"])
        let firstAt = try #require(threads.first).operation.localCreatedAt
        let laterAt = try #require(sends.first).operation.localCreatedAt
        #expect(firstAt < laterAt)
    }

    /// The person took the first comment back after the phone had tried to send it, as 1.1 did while its memory
    /// waited. The deletion knows it by its own operation, so a copy under a new one would go out. The next comment
    /// makes the chat in its place.
    @Test func aCommentThatWasTakenBackStaysBehind() async throws {
        let phone = try await phoneWithWaitingMemory()
        let takenBack = try await queueComment(
            CreateChatThreadPayload(subject: .memory(waitingID), coupleID: coupleID, body: "Never mind"),
            .createChatThreadWithMessage, on: phone
        )
        for body in ["Miss you already", "Same flight next time?"] {
            try await queueComment(
                SendChatMessagePayload(subject: .memory(waitingID), coupleID: coupleID, threadID: nil, body: body),
                .sendThreadMessage, on: phone
            )
        }
        try await phone.pending.markRetryableFailure(
            clientOperationID: takenBack.id, failure: PendingSyncFailure(kind: .other, description: "Refused"),
            nextRetryAt: .now.addingTimeInterval(60), at: .now
        )
        try await queueComment(
            DeleteChatMessagePayload(subjectID: waitingID, target: .sentBy(operationID: takenBack.id)),
            .deleteThreadMessage, on: phone
        )
        let create = try #require(try await phone.queued(.createMemory).first)

        _ = try await phone.createHandler.send(create, context: phone.context)

        let creates = try await phone.queued(.createChatThreadWithMessage)
        let kept = try creates.map {
            try JSONDecoder().decode(CreateChatThreadPayload.self, from: $0.requestData ?? Data())
        }
        #expect(kept.map(\.body) == ["Never mind", "Miss you already"])
        #expect(kept.map(\.subject) == [.memory(waitingID), .memory(joinedID)])
        #expect(creates.first?.operation.id == takenBack.id)
        let later = try await phone.queued(.sendThreadMessage).map {
            try JSONDecoder().decode(SendChatMessagePayload.self, from: $0.requestData ?? Data())
        }
        #expect(later.map(\.body) == ["Same flight next time?"])
        #expect(later.map(\.subject) == [.memory(joinedID)])

        try await phone.pending.markSucceeded(clientOperationID: create.operation.id, at: .now)
        let chat = ChatTestGateway(threadID: UUID(), messageID: UUID())
        let cache = FileThreadChatCache(directoryURL: .temporaryDirectory.appending(path: UUID().uuidString))
        for _ in 0 ..< 2 {
            try await PendingSyncOperationDrainStream(
                handlers: [
                    CreateChatThreadOperationHandler(gateway: chat, cache: cache),
                    SendChatMessageOperationHandler(gateway: chat, cache: cache),
                    DeleteChatMessageOperationHandler(gateway: chat, cache: cache)
                ],
                beginBackgroundTime: { {} }, reloadWidgets: { _ in }
            ).push(context: phone.context)
        }
        #expect(await chat.deletedMessageIDs == [takenBack.id, takenBack.id])
        #expect(await chat.createCallCount == 1)
        #expect(await chat.sendCallCount == 1)
        for kind in [SyncPendingOperationKind.createChatThreadWithMessage, .sendThreadMessage, .deleteThreadMessage] {
            #expect(try await phone.queued(kind).isEmpty)
        }
    }

    /// The person deletes two comments while the first one moves: one that was never tried, which leaves the queue at
    /// once, and one that was.
    @Test func aCommentDeletedWhileTheOthersMoveStaysBehind() async throws {
        let phone = try await phoneWithWaitingMemory()
        var comments: [SyncClientOperation] = []
        for body in ["Miss you already", "Never mind", "Nor this"] {
            comments.append(try await queueComment(
                SendChatMessagePayload(subject: .memory(waitingID), coupleID: coupleID, threadID: nil, body: body),
                .sendThreadMessage, on: phone
            ))
        }
        let (untried, tried) = (comments[1], comments[2])
        try await phone.pending.markRetryableFailure(
            clientOperationID: tried.id, failure: PendingSyncFailure(kind: .other, description: "Refused"),
            nextRetryAt: nil, at: .now
        )
        let deletion = PendingSyncOperationRequest(
            ownerUserID: me, operation: phone.nextOperation(), operationKind: .deleteThreadMessage,
            idempotencyScope: "thread-message:\(tried.id.encryptionID)",
            requestData: try JSONEncoder().encode(
                DeleteChatMessagePayload(subjectID: waitingID, target: .sentBy(operationID: tried.id))
            )
        )
        let store = HookedPendingStore(phone.pending) { [phone] in
            #expect(try await phone.pending.discardUnsent(clientOperationID: untried.id))
            try await phone.pending.enqueue(deletion)
        }
        let create = try #require(try await phone.queued(.createMemory).first)

        _ = try await phone.createHandler.send(create, context: SyncContext(
            session: SyncSession(userID: me), reason: .manualRefresh, pendingOperationStore: store
        ))

        let left = try await phone.queued(.sendThreadMessage)
        let bodies = try left.map {
            try JSONDecoder().decode(SendChatMessagePayload.self, from: $0.requestData ?? Data()).body
        }
        #expect(Set(bodies) == ["Miss you already", "Nor this"])
        #expect(left.map(\.operation.id).contains(tried.id))
        #expect(!left.map(\.operation.id).contains(comments[0].id))
    }

    /// The server put the photo into the partner's memory, and the phone never heard. Then the person took
    /// it out, alone or for another one. Only the same request again tells the phone which memory that is.
    @Test(arguments: [nil, "Rain"], [false, true])
    func aRemovedPhotoThatJoinedWithoutAnAnswerComesOffAgain(note: String?, isReplaced: Bool) async throws {
        let phone = try await phoneWithWaitingMemory(note: note)
        let create = try #require(try await phone.queued(.createMemory).first)
        await phone.server.loseNextCreateAnswer()
        await #expect(throws: URLError.self) { try await phone.createHandler.send(create, context: phone.context) }
        #expect(await phone.server.visiblePhotos(of: me) == [myPhoto])

        _ = try await phone.service.removeMemoryMedia(
            ownerUserID: me, memoryID: waitingID, memoryMediaID: myPhoto, operation: phone.nextOperation()
        )
        let right = Self.photo(owner: me, sortOrder: 2)
        if isReplaced {
            try await add(right, on: phone)
            // The app quits right after the memory got the new photo, so it goes before the removal.
            let emptied = try #require(try await phone.queued(.createMemory).first)
            _ = try await phone.createHandler.send(emptied, context: phone.context)
        }
        try await phone.drain()

        #expect(await phone.server.visiblePhotos(of: me) == (isReplaced ? [right.mediaAssetID] : []))
        #expect(await phone.server.visiblePhotos(of: partner) == [partnerPhoto])
        #expect(await phone.server.notes[me]?.body == ["Bergen", note].compactMap(\.self).joined(separator: "\n\n"))
        #expect(try await phone.isSettled())
    }

    @Test func aPhotoAddedAfterTheAppEndedMidJoinReachesTheJoinedMemory() async throws {
        let phone = try await phoneWithWaitingMemory()
        let first = Self.photo(owner: me, sortOrder: 2)
        try await add(first, on: phone)
        try await joinThenEndTheApp(phone)

        let second = Self.photo(owner: me, sortOrder: 3)
        try await add(second, on: phone)
        try await phone.drain()

        #expect(await phone.server.visiblePhotos(of: me) == [myPhoto, first.mediaAssetID, second.mediaAssetID])
        #expect(try await phone.isSettled())
    }

    @Test func aDeleteAfterTheAppEndedMidJoinTakesTheirNoteAndPhotosOffThePartnersMemory() async throws {
        let phone = try await phoneWithWaitingMemory()
        _ = try await phone.service.upsertMemoryNote(
            ownerUserID: me, memoryID: waitingID, expectedRevision: nil, body: "Rain all week",
            operation: phone.nextOperation()
        )
        try await add(Self.photo(owner: me, sortOrder: 2), on: phone)
        try await joinThenEndTheApp(phone)

        _ = try await phone.service.hideMemory(
            ownerUserID: me, memoryID: waitingID, expectedRevision: 1, operation: phone.nextOperation()
        )
        try await phone.drain()

        let server = phone.server
        #expect(await server.isDeleted == false)
        #expect(await server.notes[me] == nil)
        #expect(await server.visiblePhotos(of: me).isEmpty)
        #expect(await server.notes[partner]?.body == "Partner's note")
        #expect(await server.visiblePhotos(of: partner) == [partnerPhoto])
        #expect(try await phone.isSettled())
    }

    /// Sends the create, which joins, and ends the app after the join queued its writes and
    /// before it failed the old ones and removed the waiting copy.
    func joinThenEndTheApp(_ phone: Phone) async throws {
        let create = try #require(try await phone.queued(.createMemory).first)
        let ending = HookedPendingStore(phone.pending) { throw HookedPendingStore.Crash() }
        let context = SyncContext(
            session: SyncSession(userID: me), reason: .manualRefresh, pendingOperationStore: ending
        )
        await #expect(throws: HookedPendingStore.Crash.self) {
            _ = try await phone.createHandler.send(create, context: context)
        }
        #expect(try await phone.store.load(ownerUserID: me, memoryID: waitingID) != nil)
    }

    @discardableResult
    private func queueComment(
        _ payload: some Encodable,
        _ kind: SyncPendingOperationKind,
        on phone: Phone
    ) async throws -> SyncClientOperation {
        let operation = phone.nextOperation()
        try await phone.pending.enqueue(PendingSyncOperationRequest(
            ownerUserID: me, operation: operation, operationKind: kind,
            idempotencyScope: "thread-chat:\(waitingID.uuidString.lowercased())",
            requestData: try JSONEncoder().encode(payload)
        ))
        return operation
    }
}
