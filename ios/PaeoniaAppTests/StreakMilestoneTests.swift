import Foundation
import Testing
@testable import PaeoniaApp

/// Covers how a phone remembers which free saves of a streak it has celebrated.
@MainActor
struct StreakMilestoneTests {
    /// Runs `body` with a store on its own UserDefaults suite, removed afterwards.
    private static func withStore(_ body: (StreakMilestoneStore) throws -> Void) throws {
        let suiteName = "StreakMilestoneTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        try body(StreakMilestoneStore(defaults: defaults))
    }

    @Test func aFreeSaveIsCelebratedOncePerUser() throws {
        try Self.withStore { store in
            let user = UUID()

            #expect(store.claimSave(on: "2026-10-12", userID: user))
            #expect(!store.claimSave(on: "2026-10-12", userID: user))
            #expect(store.claimSave(on: "2026-10-12", userID: UUID()))
            // A later save is a new moment.
            #expect(store.claimSave(on: "2026-11-02", userID: user))
        }
    }
}
