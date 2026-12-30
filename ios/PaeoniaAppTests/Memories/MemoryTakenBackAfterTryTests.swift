import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

/// A new memory that the phone tried to send, got no answer about, and that the person then deleted.
@MainActor
struct MemoryTakenBackAfterTryTests {
    enum Content: Int, CaseIterable {
        case onlyText = 0
        /// Every file had arrived before the try.
        case twoPhotos = 2
    }

    /// What became of the try.
    enum Fate: CaseIterable {
        case lost, arrived, arrivesLate
    }

    @Test(arguments: Content.allCases, Fate.allCases)
    func itIsNeverSentAgainAndThePartnerDoesNotKeepIt(content: Content, fate: Fate) async throws {
        let phone = try await DeletingPhone()
        let memoryID = try await phone.saveAndTry(content, fate: fate)
        let deleted = try await phone.delete(.memory, of: memoryID)

        // The server takes the phone's next word, and the app closes before the answer.
        await phone.server.loseAnswers(true)
        try await phone.drain()
        try await phone.phone.queue.resetInFlight(ownerUserID: phone.owner)
        await phone.server.loseAnswers(false)
        for _ in 0 ..< 3 { try await phone.drain() }
        await phone.server.deliverLateCreates()

        #expect(await phone.server.creates == 1)
        #expect(await phone.server.memories.keys.contains(memoryID) == (fate == .arrived))
        #expect(await !phone.server.has(deleted))
        #expect(try await phone.shows(deleted) == false)
        #expect(try await phone.isIdle())
        #expect(phone.phone.sealedCopies.isEmpty)
    }

    /// Up to 1.1 the deletion went to the server while its memory was still in line, and got a longer delay for every
    /// refusal. When the app opens after that delay, one run finds both of them.
    @Test(arguments: Content.allCases, [Fate.lost, .arrived])
    func aRowFromAnEarlierVersionEndsAsSoonAsTheNetworkIsBack(content: Content, fate: Fate) async throws {
        for (delay, reason) in [(110.0, SyncRequestReason.reconnected), (-60, .startup)] {
            try await rowsFromAnEarlierVersionEnd(content, fate, deletionDueIn: delay, reason)
        }
    }

    private func rowsFromAnEarlierVersionEnd(
        _ content: Content, _ fate: Fate, deletionDueIn delay: TimeInterval, _ reason: SyncRequestReason
    ) async throws {
        let phone = try await DeletingPhone()
        let memoryID = try await phone.saveAndTry(content, fate: fate)
        let deleted = try await phone.delete(.memory, of: memoryID)
        try phone.phone.changeQueue { write in
            let isDeletion = write.operationKind == .hideMemory
            write.status = .failedRetryable
            write.attemptCount = isDeletion ? 5 : 4
            write.lastAttemptAt = .now
            write.lastFailureKindRawValue = isDeletion ? "other" : "offline"
            write.nextRetryAt = .now.addingTimeInterval(isDeletion ? delay : 90)
        }

        // The second run is the one the queue asks for when the first is over.
        try await phone.drain(reason)
        #expect(try await phone.phone.queue.nextPendingOperationDate(ownerUserID: phone.owner, now: .now).map {
            $0 <= .now
        } != false)
        try await phone.drain(.localChange)

        #expect(await phone.server.creates == 1)
        #expect(await !phone.server.has(deleted))
        #expect(try await phone.shows(deleted) == false)
        #expect(try await phone.isIdle())
    }

    @Test(arguments: Content.allCases, Fate.allCases)
    func whatThePersonAddedToItAfterTheTryEndsToo(content: Content, fate: Fate) async throws {
        let phone = try await DeletingPhone()
        let memoryID = try await phone.saveAndTry(content, fate: fate)
        #expect(await phone.phone.addPhoto(to: memoryID))
        #expect(await phone.phone.edit(memoryID, title: "Loch", date: "2026-07-01"))
        _ = try await phone.phone.service.upsertMemoryNote(
            ownerUserID: phone.owner, memoryID: memoryID, expectedRevision: nil, body: "Colder than it looks",
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 45)
        )
        try await phone.phone.comment(on: memoryID)
        try await phone.addToChat(of: memoryID)
        // The server has no such memory, or the person has deleted it.
        await phone.phone.chat.setSendError(PaeoniaConvexError.server(
            code: "42501", message: "active entitled memory access is required"
        ))
        let deleted = try await phone.delete(.memory, of: memoryID)

        for _ in 0 ..< 3 { try await phone.drain() }
        await phone.server.deliverLateCreates()

        #expect(await phone.server.creates == 1)
        #expect(await !phone.server.has(deleted))
        #expect(try await phone.shows(deleted) == false)
        #expect(try await phone.isIdle())
        for kind in [SyncPendingOperationKind.createChatThreadWithMessage, .sendThreadMessage] {
            #expect(try await phone.phone.queue.operationsForMediaRetention(
                ownerUserID: phone.owner, kind: kind
            )?.isEmpty == true)
        }
    }

    /// The server remembers an operation ID for 30 days, so an older one can't be used up. The deletion asks about the
    /// memory itself. Without a subscription for that long, a tried memory looks as if it never was.
    @Test(arguments: Content.allCases, [Fate.lost, .arrived])
    func anOldOneIsNotSentEither(content: Content, fate: Fate) async throws {
        let phone = try await DeletingPhone()
        let memoryID = try await phone.saveAndTry(content, fate: fate)
        try await phone.pass(days: 40)
        try await phone.start()
        #expect(try await phone.queued(.createMemory).map(\.attemptCount) == [0])
        let deleted = try await phone.delete(.memory, of: memoryID)
        for _ in 0 ..< 3 { try await phone.drain() }

        #expect(await phone.server.creates == 1)
        #expect(await !phone.server.has(deleted))
        #expect(try await phone.shows(deleted) == false)
        #expect(try await phone.isIdle())
    }

    enum Place: CaseIterable { case ordinary, ofACallThatThePartnerKept }

    /// Only the server's word about the operation says that it has the memory. Until then both stay in line. Both
    /// partners' phones pick the same ID for the memory of a call. If the deletion took the partner's first, nothing
    /// would know that the person's photo was taken back too.
    @Test(arguments: Place.allCases)
    func anyOtherAnswerKeepsItInLine(place: Place) async throws {
        let phone = try await DeletingPhone()
        let (callID, partnersPhoto) = (UUID(), UUID())
        let memoryID: UUID
        if place == .ordinary {
            memoryID = try await phone.saveAndTry(.twoPhotos, fate: .arrivesLate)
        } else {
            memoryID = MemoriesViewModel.callMemoryID(callID)
            _ = await phone.server.addPartnersMemory(memoryID, photo: partnersPhoto)
            try await phone.saveCallPhoto(callID, in: memoryID)
            try await phone.tryOnce(fate: .arrivesLate)
        }
        let deleted = try await phone.delete(.memory, of: memoryID)

        for answer: any Error in [
            PaeoniaConvexError.server(code: "42501", message: "active entitled memory access is required"),
            PaeoniaConvexError.server(code: "23505", message: "duplicate key value violates unique constraint"),
            PaeoniaConvexError.http(status: 503, body: ""),
            URLError(.notConnectedToInternet)
        ] {
            await phone.server.failUseUp(answer)
            for _ in 0 ..< 3 { try await phone.drain() }
            for kind in [SyncPendingOperationKind.createMemory, .hideMemory] {
                #expect(try await phone.queued(kind).count == 1)
            }
            #expect(try await phone.shows(deleted) == false)
        }
        await phone.server.failUseUp(nil)
        for _ in 0 ..< 2 { try await phone.drain() }
        await phone.server.deliverLateCreates()

        #expect(await phone.server.creates == 1)
        #expect(await !phone.server.has(deleted))
        #expect(await phone.server.everShown.isSubset(of: [partnersPhoto]))
        #expect(try await phone.isIdle())
    }

    /// The person deletes the memory while its photo goes up again. The next try would have been the one that arrives.
    @Test(arguments: [Fate.lost, .arrived])
    func oneDeletedDuringItsNextTryIsNotSent(fate: Fate) async throws {
        let phone = try await DeletingPhone()
        let memoryID = try await phone.saveAndTry(.twoPhotos, fate: fate)
        let memory = try #require(phone.model.record(for: memoryID))
        await phone.server.duringNextUpload { await phone.model.deleteMemory(memory) }
        for _ in 0 ..< 3 { try await phone.drain() }

        #expect(await phone.server.creates == 1)
        #expect(await !phone.server.has(.memory(memoryID)))
        #expect(try await phone.shows(.memory(memoryID)) == false)
        #expect(try await phone.isIdle())
        #expect(phone.phone.sealedCopies.isEmpty)
    }
}

private extension DeletingPhone {
    /// Saves a memory and tries it once, without an answer.
    func saveAndTry(
        _ content: MemoryTakenBackAfterTryTests.Content, fate: MemoryTakenBackAfterTryTests.Fate
    ) async throws -> UUID {
        let memoryID = try await phone.saveMemory(photos: content.rawValue)
        try await tryOnce(fate: fate)
        return memoryID
    }

    func tryOnce(fate: MemoryTakenBackAfterTryTests.Fate) async throws {
        if fate == .arrived { await server.loseAnswers(true) } else { await server.loseCreates(true) }
        try await drain()
        await server.loseAnswers(false)
        await server.loseCreates(false)
        if fate == .lost { await server.dropLateCreates() }
        #expect(try await queued(.createMemory).map(\.hasBeenAttempted) == [true])
    }

    /// A message that waits for the first one, which makes the chat.
    func addToChat(of memoryID: UUID) async throws {
        let payload = SendChatMessagePayload(
            subject: .memory(memoryID), coupleID: phone.couple, threadID: nil, body: "And so clear"
        )
        try await phone.queue.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: SyncClientOperation(clientID: UUID(), clientSequence: 2),
            operationKind: .sendThreadMessage, idempotencyScope: "chat",
            requestData: JSONEncoder().encode(payload)
        ))
    }
}
