import Foundation
import Testing
@testable import PaeoniaApp

/// How the board games read the queue of unsent actions, and how an action
/// becomes a queue entry.
struct BoardGamePendingWorkTests {
    private typealias Fixture = BoardGameDataFixture

    private let me = Fixture.me
    private let pending = InMemoryPendingSyncOperationRepository()
    private let game = Fixture.game()

    @Test func theQueueReadsBackMovesAndRematchesInTheOrderTheyWereMade() async throws {
        let finished = Fixture.game(moves: Fixture.connectFourWin, finished: true, winner: me)
        try await Fixture.enqueue(.rematch(Fixture.rematch(of: finished)), sequence: 3, in: pending)
        try await Fixture.enqueue(.move(Fixture.move(5, on: game)), sequence: 2, in: pending)
        try await Fixture.enqueue(.move(Fixture.move(4, on: game)), sequence: 1, in: pending)

        let actions = try #require(await BoardGamePendingWork.load(from: pending, ownerUserID: me))

        #expect(actions == [
            .move(Fixture.move(4, on: game)),
            .move(Fixture.move(5, on: game)),
            .rematch(Fixture.rematch(of: finished))
        ])
    }

    @Test func theSequenceDecidesTheOrderEvenWhenTheClockWentBack() async throws {
        // The second move was made after the phone's clock was set back a minute.
        let later = SyncClientOperation(
            clientID: UUID(),
            clientSequence: 9,
            localCreatedAt: Fixture.now.addingTimeInterval(-60)
        )
        try await Fixture.enqueue(.move(Fixture.move(5, on: game)), sequence: 1, in: pending)
        try await pending.enqueue(
            BoardGamePendingWork.request(for: .move(Fixture.move(4, on: game)), ownerUserID: me, operation: later)
        )

        let actions = try #require(await BoardGamePendingWork.load(from: pending, ownerUserID: me))

        #expect(actions == [.move(Fixture.move(5, on: game)), .move(Fixture.move(4, on: game))])
    }

    @Test func anEmptyQueueReadsAsEmptyAndAnotherPersonsActionsAreNotMine() async throws {
        try await pending.enqueue(
            BoardGamePendingWork.request(
                for: .move(Fixture.move(5, on: game)),
                ownerUserID: Fixture.partner,
                operation: Fixture.operation(sequence: 1)
            )
        )

        let actions = await BoardGamePendingWork.load(from: pending, ownerUserID: me)

        #expect(actions == [])
    }

    @Test func aPayloadThatDoesNotDecodeIsSkipped() async throws {
        try await pending.enqueue(
            PendingSyncOperationRequest(
                ownerUserID: me,
                operation: Fixture.operation(sequence: 1),
                operationKind: .boardGameMove,
                idempotencyScope: "board-game:connect_four",
                requestData: Data("not json".utf8)
            )
        )
        try await Fixture.enqueue(.move(Fixture.move(5, on: game)), sequence: 2, in: pending)

        let actions = await BoardGamePendingWork.load(from: pending, ownerUserID: me)

        #expect(actions == [.move(Fixture.move(5, on: game))])
    }

    private func failedWhileOnline(_ kind: GameKind = .connectFour) async -> Bool {
        await BoardGamePendingWork.failedWhileOnline(kind: kind, from: pending, ownerUserID: me)
    }

    private func hasFailedAttempt(_ kind: GameKind = .connectFour) async -> Bool {
        await BoardGamePendingWork.hasFailedAttempt(kind: kind, from: pending, ownerUserID: me)
    }

    @Test func aFirstSendIsNotAFailure() async throws {
        try await Fixture.enqueue(.move(Fixture.move(4, on: game)), sequence: 1, in: pending)

        #expect(await !hasFailedAttempt())
        #expect(await !failedWhileOnline())
    }

    @Test func aWaitBehindAnEarlierActionIsAnAttemptButNotAFailureWhileOnline() async throws {
        let waiting = try await Fixture.enqueue(.move(Fixture.move(4, on: game)), sequence: 1, in: pending)

        // The drain records a wait behind an earlier action as "Retry later".
        try await pending.markSending(clientOperationID: waiting.id, at: Fixture.now)
        try await pending.markRetryableFailure(
            clientOperationID: waiting.id,
            failure: .retryLater,
            nextRetryAt: nil,
            at: Fixture.now
        )

        #expect(await hasFailedAttempt())
        #expect(await !failedWhileOnline())
    }

    @Test func aTryThatReachedTheServerAndFailedIsAFailureWhileOnline() async throws {
        let refused = try await Fixture.enqueue(.move(Fixture.move(4, on: game)), sequence: 1, in: pending)

        try await pending.markSending(clientOperationID: refused.id, at: Fixture.now)
        try await pending.markRetryableFailure(
            clientOperationID: refused.id,
            failure: PendingSyncFailure(PaeoniaConvexError.http(status: 503, body: "")),
            nextRetryAt: nil,
            at: Fixture.now
        )

        #expect(await failedWhileOnline())
        #expect(await hasFailedAttempt())
    }

    @Test func aLostConnectionIsNotAFailureWhileOnline() async throws {
        let offline = try await Fixture.enqueue(.move(Fixture.move(4, on: game)), sequence: 1, in: pending)

        try await pending.markSending(clientOperationID: offline.id, at: Fixture.now)
        try await pending.markRetryableFailure(
            clientOperationID: offline.id,
            failure: PendingSyncFailure(kind: .offline, description: "Error Domain=NSURLErrorDomain Code=-1009"),
            nextRetryAt: nil,
            at: Fixture.now
        )

        #expect(await hasFailedAttempt())
        #expect(await !failedWhileOnline())
    }

    /// The board games share their kinds of write, so "Try again" in one must leave the others alone.
    @Test func tryingAgainInOneGameLeavesTheOtherGamesWaiting() async throws {
        let later = Date.now.addingTimeInterval(3_600)
        let dots = Fixture.game(kind: .dotsAndBoxes, id: UUID())
        let moves = [Fixture.move(4, on: game), Fixture.move(4, on: dots)]
        for (index, move) in moves.enumerated() {
            let refused = try await Fixture.enqueue(.move(move), sequence: Int64(index + 1), in: pending)
            try await pending.markSending(clientOperationID: refused.id, at: Fixture.now)
            try await pending.markRetryableFailure(
                clientOperationID: refused.id,
                failure: PendingSyncFailure(PaeoniaConvexError.http(status: 503, body: "")), nextRetryAt: later,
                at: Fixture.now
            )
        }

        await pending.endRetryDelays(
            ofMoves: [.boardGameMove, .boardGameRematch], scope: BoardGamePendingWork.scope(for: .connectFour), for: me
        )

        let ready = try await pending.readyOperations(ownerUserID: me, limit: 10, now: .now)
        #expect(ready.map(\.idempotencyScope) == ["board-game:connect_four"])
    }

    @Test func aFailureOfOneGameDoesNotShowOnAnother() async throws {
        let refused = try await Fixture.enqueue(.move(Fixture.move(4, on: game)), sequence: 1, in: pending)
        try await pending.markSending(clientOperationID: refused.id, at: Fixture.now)
        try await pending.markRetryableFailure(
            clientOperationID: refused.id,
            failure: PendingSyncFailure(PaeoniaConvexError.http(status: 503, body: "")),
            nextRetryAt: nil,
            at: Fixture.now
        )

        #expect(await !failedWhileOnline(.dotsAndBoxes))
        #expect(await !hasFailedAttempt(.dotsAndBoxes))
    }
}
