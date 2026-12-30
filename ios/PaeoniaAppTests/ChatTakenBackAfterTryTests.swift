// Only a simulator's throwaway test host may hold the shared caches that a purge clears.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import Testing
@testable import PaeoniaApp

/// A message that the phone tried to send, got no answer about, and that the person then took back.
@MainActor
struct ChatTakenBackAfterTryTests {
    typealias Writing = LapsePhone.Writing

    /// What became of the try.
    enum Fate: CaseIterable {
        case lost, arrived, arrivesLate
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
}
#endif
