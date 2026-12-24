import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct LiveOpeningTests {
    private static let letters = "letters:get_letters"
    private static let memories = "memories:get_memories"

    private let demand = LiveFeedDemand()
    /// How many times the app started to settle, and when the test lets it finish.
    private let started = LockedBox(0)
    private let finished = LockedBox(0)

    private func makeOpening() -> LiveOpening {
        LiveOpening(demand: demand) { [started, finished] in
            started.mutate { $0 += 1 }
            let turn = started.value
            while finished.value < turn {
                try await Task.sleep(for: .milliseconds(1))
            }
        }
    }

    private func settle(_ opening: LiveOpening, turn: Int) async {
        #expect(await waitUntil { started.value == turn })
        #expect(!opening.allows(Self.letters))
        finished.mutate { $0 = turn }
        #expect(await waitUntil { await opening.allows(Self.letters) })
    }

    @Test func theRestWaitsUntilTheOpenAppHasSettledAndClosesInTheBackground() async {
        let opening = makeOpening()
        #expect(opening.allows("access:get_access_snapshot"))
        #expect(!opening.allows(Self.letters))

        opening.becameActive()
        opening.connectionChanged(isConnected: true)
        #expect(started.value == 0)
        opening.startWaiting()
        await settle(opening, turn: 1)

        // Another one in the settled app opens at once.
        opening.startWaiting()
        #expect(opening.allows(Self.letters))

        // Leaving for Control Center and back changes nothing.
        opening.becameActive()
        #expect(opening.allows(Self.letters))

        opening.enteredBackground()
        #expect(!opening.allows(Self.letters))
        #expect(opening.allows("access:get_access_snapshot"))
        opening.becameActive()
        await settle(opening, turn: 2)

        // A drop in the open app keeps every subscription, as ConvexMobile resumes them.
        opening.connectionChanged(isConnected: false)
        #expect(opening.allows(Self.letters))
    }

    @Test func aSocketThatDiedInTheBackgroundStartsTheWaitAgain() async {
        let opening = makeOpening()
        opening.startWaiting()
        opening.becameActive()
        opening.connectionChanged(isConnected: true)
        #expect(await waitUntil { started.value == 1 })

        opening.connectionChanged(isConnected: false)
        finished.mutate { $0 = 1 }
        opening.connectionChanged(isConnected: true)
        await settle(opening, turn: 2)
    }

    @Test func aLaterSubscriptionStartsTheWaitAgain() async {
        let opening = makeOpening()
        opening.becameActive()
        opening.connectionChanged(isConnected: true)
        opening.startWaiting()
        #expect(await waitUntil { started.value == 1 })

        opening.startWaiting()
        finished.mutate { $0 = 1 }
        await settle(opening, turn: 2)
    }

    @Test func theTabOnScreenNeverWaits() {
        let opening = makeOpening()
        #expect(!opening.allows(Self.memories))

        demand.hold([.memoriesTab], for: .visibleTab)
        #expect(opening.allows(Self.memories))
        #expect(!opening.allows(Self.letters))
    }
}
