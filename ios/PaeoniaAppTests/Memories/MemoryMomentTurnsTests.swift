import Foundation
import Testing
@testable import PaeoniaApp

/// The three ways a saved memory arrives take turns, and a turn counts only when someone saw it.
struct MemoryMomentTurnsTests {
    private let suiteName = "MemoryMomentTurnsTests.\(UUID().uuidString)"

    private func restarted() throws -> MemoryMomentTurns {
        MemoryMomentTurns(defaults: try #require(UserDefaults(suiteName: suiteName)))
    }

    @Test func takesTurnsAcrossRestartsAndStartsOverAfterSignOut() throws {
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        var seen: [MemoryMomentStyle] = []
        for _ in 0..<4 {
            let style = try restarted().next
            try restarted().played(style)
            seen.append(style)
        }
        #expect(seen == [.develop, .print, .page, .develop])

        try restarted().clear()
        #expect(try restarted().next == .develop)
    }

    @Test func keepsTheTurnOfAStyleNobodySaw() throws {
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        try restarted().played(.develop)
        #expect(try restarted().next == .print)
        // Its form closed another way, so it never played.
        #expect(try restarted().next == .print)
    }
}
