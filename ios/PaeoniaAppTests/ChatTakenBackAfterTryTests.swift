// Only a simulator's throwaway test host may hold the shared caches that a purge clears.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

/// A message that the phone tried to send, got no answer about, and that the person then took back.
@MainActor
struct ChatTakenBackAfterTryTests {
    typealias Place = ChatAfterLapseTests.Place
    typealias Writing = LapsePhone.Writing

    /// What became of the try.
    enum Fate: CaseIterable {
        case lost, arrived, arrivesLate
    }

    @Test(arguments: Writing.allCases, Fate.allCases)
    func itIsNeverSentAgainAndThePartnerDoesNotKeepIt(writing: Writing, fate: Fate) async throws {
        for place in [Place.ongoing, .newQuestion] {
            let phone = try LapsePhone()
            defer { phone.cleanUp() }
            let subject = place.subject
            let message = try await phone.writeAndTry(writing, in: subject, isFirst: place != .ongoing, fate: fate)
            let waiting = try #require(await phone.shown(in: subject).first)
            #expect(try await phone.takeBack(waiting) == .awaitingConfirmation)
            let tries = await phone.server.tries.count

            // The server takes the phone's next word, and the app closes before the answer.
            await phone.server.losesAnswers(true)
            try await phone.drain()
            try await phone.relaunch()
            await phone.server.losesAnswers(false)
            for _ in 0 ..< 3 { try await phone.drain() }
            await phone.server.deliverLateTries()

            #expect(await phone.server.tries.count == tries)
            #expect(await phone.server.messages.isEmpty)
            #expect(await phone.server.arrived == (fate == .arrived ? [message.id] : []))
            #expect(await phone.shown(in: subject).allSatisfy(\.isDeleted))
            #expect(try await phone.isIdle())
        }
    }

    /// Up to 1.1 a look at the queue without a network counted as a try. The deletion waited behind the send, got a
    /// longer delay for every look, and did not say which message it meant.
    @Test(arguments: Writing.allCases, [Fate.lost, .arrived])
    func aRowFromAnEarlierVersionEndsAsSoonAsTheNetworkIsBack(writing: Writing, fate: Fate) async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let message = try await phone.writeAndTry(writing, in: .couple, fate: fate)
        _ = try await phone.takeBack(try #require(await phone.shown(in: .couple).first))
        try phone.makeDeletionLikeAnEarlierVersion(of: message)
        let tries = await phone.server.tries.count

        // The second run is the one the queue asks for when the first is over.
        try await phone.drain(reason: .reconnected)
        #expect(try await phone.queue.nextPendingOperationDate(ownerUserID: phone.owner, now: .now).map {
            $0 <= .now
        } != false)
        try await phone.drain(reason: .localChange)

        #expect(await phone.server.tries.count == tries)
        #expect(await phone.server.messages.isEmpty)
        #expect(try await phone.isIdle())
    }

    /// Waiting for the message is no failure of the deletion, so nothing holds it when the network is back.
    @Test func theDeletionGetsNoDelayWhileItsMessageIsInLine() async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        _ = try await phone.writeAndTry(.text, in: .couple, fate: .arrived)
        _ = try await phone.takeBack(try #require(await phone.shown(in: .couple).first))
        await phone.server.fail(URLError(.notConnectedToInternet))
        for _ in 0 ..< 3 { try await phone.drain() }
        let deletion = try #require(
            try await phone.queue.inFlightOperations(ownerUserID: phone.owner, kind: .deleteThreadMessage).first
        )
        #expect(deletion.attemptCount == 0)
        #expect(deletion.nextRetryAt == nil)

        await phone.server.fail(nil)
        try await phone.drain(reason: .reconnected)

        #expect(await phone.server.messages.isEmpty)
        #expect(try await phone.isIdle())
    }

    /// Only the server's word about the operation says that it has the message. Until then the message stays in line.
    @Test func anyOtherAnswerKeepsItInLine() async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        try await phone.write(.photo, in: .couple, hoursAgo: 30)
        await phone.server.losesRequests(true)
        try await phone.drain()
        await phone.server.losesRequests(false)
        _ = try await phone.takeBack(try #require(await phone.shown(in: .couple).first))
        let tries = await phone.server.tries.count

        for answer: any Error in [
            PaeoniaConvexError.server(code: "42501", message: "active entitled thread access is required"),
            PaeoniaConvexError.server(code: "23505", message: "duplicate key value violates unique constraint"),
            PaeoniaConvexError.http(status: 503, body: ""),
            URLError(.notConnectedToInternet)
        ] {
            await phone.server.fail(answer)
            for _ in 0 ..< 3 { try await phone.drain() }
            for kind in [SyncPendingOperationKind.sendThreadMessage, .deleteThreadMessage] {
                #expect(try await phone.queue.inFlightOperations(ownerUserID: phone.owner, kind: kind).count == 1)
            }
            #expect(await phone.shown(in: .couple).isEmpty)
        }
        await phone.server.fail(nil)
        try await phone.drain()
        await phone.server.deliverLateTries()

        #expect(await phone.server.tries.count == tries)
        #expect(await phone.server.messages.isEmpty)
        #expect(try await phone.isIdle())
    }
}

private extension LapsePhone {
    /// Writes the message and tries it once, without an answer.
    func writeAndTry(
        _ writing: Writing, in subject: ThreadChatSubject, isFirst: Bool = false,
        fate: ChatTakenBackAfterTryTests.Fate
    ) async throws -> SyncClientOperation {
        let message = try await write(writing, in: subject, hoursAgo: 0, isFirst: isFirst)
        if fate == .arrived { await server.losesAnswers(true) } else { await server.losesRequests(true) }
        try await drain()
        await server.losesAnswers(false)
        await server.losesRequests(false)
        if fate == .lost { await server.dropLateTries() }
        return message
    }

    func makeDeletionLikeAnEarlierVersion(of send: SyncClientOperation) throws {
        let context = ModelContext(queue.container)
        let rows = try context.fetch(FetchDescriptor<LocalPendingSyncOperation>())
        let message = try #require(rows.first { $0.clientOperationID == send.id })
        let deletion = try #require(rows.first { $0.operationKind == .deleteThreadMessage })
        message.attemptCount = 4
        message.lastFailureKindRawValue = "offline"
        message.nextRetryAt = .now.addingTimeInterval(90)
        deletion.requestData = Data("""
        {"subjectID":"\(ThreadChatSubject.couple.id)","target":{"sentBy":{"operationID":"\(send.id)"}}}
        """.utf8)
        deletion.status = .failedRetryable
        deletion.attemptCount = 5
        deletion.lastAttemptAt = .now
        deletion.lastFailureKindRawValue = "waiting"
        deletion.lastError = "Retry later"
        deletion.nextRetryAt = .now.addingTimeInterval(110)
        try context.save()
        PendingSyncOperationCache.shared.invalidate(container: queue.container, ownerUserID: owner)
    }
}
#endif
