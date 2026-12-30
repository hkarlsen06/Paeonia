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
    /// longer delay for every look, and did not say which message it meant. When the app opens after that delay, one
    /// run finds both of them.
    @Test(arguments: Writing.allCases, [Fate.lost, .arrived])
    func aRowFromAnEarlierVersionEndsAsSoonAsTheNetworkIsBack(writing: Writing, fate: Fate) async throws {
        for (delay, reason) in [(110.0, SyncRequestReason.reconnected), (-60, .startup)] {
            try await rowsFromAnEarlierVersionEnd(writing, fate, deletionDueIn: delay, reason)
        }
    }

    private func rowsFromAnEarlierVersionEnd(
        _ writing: Writing, _ fate: Fate, deletionDueIn delay: TimeInterval, _ reason: SyncRequestReason
    ) async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let message = try await phone.writeAndTry(writing, in: .couple, fate: fate)
        _ = try await phone.takeBack(try #require(await phone.shown(in: .couple).first))
        try phone.makeDeletionLikeAnEarlierVersion(of: message, dueIn: delay)
        let tries = await phone.server.tries.count

        // The second run is the one the queue asks for when the first is over.
        try await phone.drain(reason: reason)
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

    /// Nothing says that the server ever refuses the last word about a message. If it does, the message asks again with
    /// the queue's own delay, which grows to two minutes, and what the person writes after it goes out at once.
    @Test(arguments: Writing.allCases, [Place.ongoing, .newQuestion])
    func oneThatTheServerKeepsRefusingHoldsNothingBack(writing: Writing, place: Place) async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let (subject, isFirst) = (place.subject, place != .ongoing)
        let first = try await phone.writeAndTry(writing, in: subject, isFirst: isFirst, fate: .arrived)
        _ = try await phone.takeBack(try #require(await phone.shown(in: subject).first))
        let photo = try await phone.write(.photo, in: subject, hoursAgo: 0)
        let text = try await phone.write(.text, in: subject, hoursAgo: 0)
        let kind = isFirst ? SyncPendingOperationKind.createChatThreadWithMessage : .sendThreadMessage

        await phone.server.failDeletions(PaeoniaConvexError.http(status: 503, body: ""))
        try await phone.drain()
        #expect(await phone.server.arrived.contains(photo.id))
        for _ in 0 ..< 7 { try await phone.drain() }
        #expect(await phone.server.arrived == [first.id, photo.id, text.id])
        let waiting = try await phone.queue.inFlightOperations(ownerUserID: phone.owner, kind: kind)
        #expect(waiting.map(\.operation.id) == [first.id])
        let delay = try #require(waiting.first.flatMap { write in
            write.lastAttemptAt.flatMap { write.nextRetryAt?.timeIntervalSince($0) }
        })
        #expect((60 ... 120).contains(delay.rounded()))
        let tries = await phone.server.deletionTries
        try await phone.drain(reason: .localChange)
        #expect(await phone.server.deletionTries == tries)

        await phone.server.failDeletions(nil)
        try await phone.drain()
        #expect(await phone.server.messages.count == 2)
        #expect(await phone.server.tries == [first.id, photo.id, text.id])
        #expect(try await phone.isIdle())
    }

    /// The first message of a chat would have made it. One the person wrote after it makes the chat instead, or
    /// joins it when the first one arrived after all.
    @Test(arguments: [Place.newQuestion, .newMemory, .newStory], [false, true])
    func theNextMessageMakesTheChat(place: Place, isFromAnEarlierVersion: Bool) async throws {
        for fate in [Fate.lost, .arrived] {
            let phone = try LapsePhone()
            defer { phone.cleanUp() }
            let subject = place.subject
            let first = try await phone.writeAndTry(.text, in: subject, isFirst: true, fate: fate)
            _ = try await phone.takeBack(try #require(await phone.shown(in: subject).first))
            // An earlier version let both wait for the chat that the first one was going to make.
            let second = try await phone.write(.photo, in: subject, hoursAgo: 0, isFirst: !isFromAnEarlierVersion)
            let third = try await phone.write(.text, in: subject, hoursAgo: 0)
            if !isFromAnEarlierVersion {
                #expect(await phone.service.hasPendingThreadCreation(
                    ownerUserID: phone.owner, coupleID: phone.couple, subjectID: subject.id
                ))
            }

            for _ in 0 ..< 3 { try await phone.drain() }
            await phone.server.deliverLateTries()

            #expect(await phone.server.arrived == (fate == .arrived ? [first.id] : []) + [second.id, third.id])
            #expect(await phone.server.messages.count == 2)
            #expect(await phone.server.tries.filter { $0 == first.id }.count == 1)
            #expect(await phone.shown(in: subject).filter { !$0.isDeleted }.map(\.delivery) == [.sent, .sent])
            #expect(try await phone.isIdle())
        }
    }

    /// Up to 1.1 every look at a message that waited for its chat counted as a try, and a message that has been tried
    /// for a day gives up. The app opens the day after, and its first run finds them all.
    @Test(arguments: [Place.newQuestion, .newMemory, .newStory], [Fate.lost, .arrived])
    func theNextMessageGoesInTheRunThatTakesTheFirstOneBack(place: Place, fate: Fate) async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let subject = place.subject
        let first = try await phone.writeAndTry(.text, in: subject, hoursAgo: 31, isFirst: true, fate: fate)
        _ = try await phone.takeBack(try #require(await phone.shown(in: subject).first))
        let second = try await phone.write(.photo, in: subject, hoursAgo: 30)
        let third = try await phone.write(.text, in: subject, hoursAgo: 29)
        try phone.changeQueue { write in
            guard write.operationKind == .sendThreadMessage else { return }
            (write.status, write.attemptCount) = (.failedRetryable, 3)
            (write.lastFailureKindRawValue, write.lastError) = ("waiting", "Retry later")
            (write.lastAttemptAt, write.nextRetryAt) = (.now.addingTimeInterval(-180), .now.addingTimeInterval(-60))
        }

        try await phone.drain(reason: .startup)

        #expect(await phone.server.arrived == (fate == .arrived ? [first.id] : []) + [second.id, third.id])
        #expect(await phone.shown(in: subject).filter { !$0.isDeleted }.map(\.delivery) == [.sent, .sent])
    }

    /// The person can write the next message in the same moment, so the chat has to know that nothing makes it now.
    @Test func aMessageWrittenAfterwardsKnowsThatItIsTheFirst() async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let subject = Place.newMemory.subject
        _ = try await phone.writeAndTry(.text, in: subject, isFirst: true, fate: .lost)
        _ = try await phone.takeBack(try #require(await phone.shown(in: subject).first))

        #expect(await phone.model(of: subject).send("The one I meant", replacingFailed: nil))
        try await phone.drain()

        #expect(await phone.server.messages.map(\.body) == ["The one I meant"])
        #expect(try await phone.isIdle())
    }
}

private extension LapsePhone {
    /// Writes the message and tries it once, without an answer.
    func writeAndTry(
        _ writing: Writing, in subject: ThreadChatSubject, hoursAgo: Double = 0, isFirst: Bool = false,
        fate: ChatTakenBackAfterTryTests.Fate
    ) async throws -> SyncClientOperation {
        let message = try await write(writing, in: subject, hoursAgo: hoursAgo, isFirst: isFirst)
        if fate == .arrived { await server.losesAnswers(true) } else { await server.losesRequests(true) }
        try await drain()
        await server.losesAnswers(false)
        await server.losesRequests(false)
        if fate == .lost { await server.dropLateTries() }
        return message
    }

    func changeQueue(_ change: (LocalPendingSyncOperation) -> Void) throws {
        let context = ModelContext(queue.container)
        try context.fetch(FetchDescriptor<LocalPendingSyncOperation>()).forEach(change)
        try context.save()
        PendingSyncOperationCache.shared.invalidate(container: queue.container, ownerUserID: owner)
    }

    func makeDeletionLikeAnEarlierVersion(of send: SyncClientOperation, dueIn delay: TimeInterval) throws {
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
        deletion.nextRetryAt = .now.addingTimeInterval(delay)
        try context.save()
        PendingSyncOperationCache.shared.invalidate(container: queue.container, ownerUserID: owner)
    }
}
#endif
