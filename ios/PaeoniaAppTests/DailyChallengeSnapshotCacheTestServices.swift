import Foundation
@testable import PaeoniaApp

/// A `DailyChallengeServicing` that returns immediately with a fixed snapshot.
actor ImmediateDailyChallengeService: DailyChallengeServicing {
    private let snapshot: DailyChallengeSnapshot

    init(snapshot: DailyChallengeSnapshot) {
        self.snapshot = snapshot
    }

    func loadToday(currentUserID _: UUID) throws -> DailyChallengeLoadResult {
        DailyChallengeLoadResult(snapshot: snapshot, streak: .none)
    }

    func startToday(currentUserID: UUID, operation _: SyncClientOperation) throws -> DailyChallengeLoadResult {
        DailyChallengeLoadResult(snapshot: .empty(currentUserID: currentUserID), streak: .none)
    }

    func loadHistory(currentUserID _: UUID) throws -> [DailyChallengeQuestion] { [] }

    func loadStreak() throws -> CoupleStreak { .none }

    func shuffleQuestion(
        currentUserID: UUID,
        operation _: SyncClientOperation
    ) throws -> DailyChallengeLoadResult {
        DailyChallengeLoadResult(snapshot: .empty(currentUserID: currentUserID), streak: .none)
    }
}
