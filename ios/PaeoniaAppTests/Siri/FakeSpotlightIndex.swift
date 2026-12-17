import Foundation
@testable import PaeoniaApp

/// Stands in for Core Spotlight at the OS boundary: the entity ids it holds, and removals
/// that fail first or never answer until `answer()`, to script a retry.
actor FakeSpotlightIndex: SiriEntityIndexClearing {
    enum Failure: Error {
        case unavailable
    }

    private(set) var indexed: Set<String>
    private(set) var removalCalls = 0
    private var failuresRemaining: Int
    private var stalls: Bool
    private var stalled: [CheckedContinuation<Void, Never>] = []

    init(indexed: Set<String> = [], failuresBeforeSuccess: Int = 0, stalls: Bool = false) {
        self.indexed = indexed
        failuresRemaining = failuresBeforeSuccess
        self.stalls = stalls
    }

    /// Lets the removals that stalled finish.
    func answer() {
        stalls = false
        stalled.forEach { $0.resume() }
        stalled = []
    }

    func removeAllEntities() async throws {
        removalCalls += 1
        if stalls {
            await withCheckedContinuation { stalled.append($0) }
        }
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw Failure.unavailable
        }
        indexed = []
    }
}
