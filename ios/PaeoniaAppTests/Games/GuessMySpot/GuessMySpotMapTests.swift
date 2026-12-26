import Foundation
import Testing
@testable import PaeoniaApp

/// "Our guesses": deleting a round, and the rounds as pins on the Memories tab's map.
@MainActor
struct GuessMySpotMapTests {
    let bergen = GuessMySpotCoordinate(latitude: 60.3913, longitude: 5.3221)
    let oslo = GuessMySpotCoordinate(latitude: 59.9139, longitude: 10.7522)

    // MARK: Deleting

    @Test func onlyTheSenderDeletesARoundBothHaveSeen() async throws {
        let cache = FileGuessMySpotCache.inMemory()
        let pending = InMemoryPendingSyncOperationRepository()
        let mine = round(sender: GameFixture.me, canDelete: true)
        let theirs = round(sender: GameFixture.partner, canDelete: true)
        let unseen = round(sender: GameFixture.me, canDelete: false)
        await cache.saveHistory(
            history([mine, theirs, unseen]),
            ownerUserID: GameFixture.me,
            ticket: cache.historyTicket()
        )
        var dependencies = GamesTestEnvironment(state: nil).dependencies()
        dependencies.guessMySpotCache = cache
        dependencies.pendingOperationStore = pending
        let viewModel = GuessMySpotHistoryViewModel(dependencies: dependencies, participants: GameFixture.participants)
        await viewModel.load()
        #expect(viewModel.rounds.count == 3)

        #expect(await viewModel.delete(theirs) == false)
        #expect(await viewModel.delete(unseen) == false)
        #expect(await viewModel.delete(mine))
        #expect(viewModel.rounds.map(\.id) == [theirs.id, unseen.id])
        let queued = try await pending.inFlightOperations(ownerUserID: GameFixture.me, kind: .guessMySpotDeleteRound)
        #expect(queued.count == 1)
        #expect(await viewModel.hasSettledDeletes == false)

        // The server refused it: the round comes back on the next read, even one that fails.
        let operation = try #require(queued.first)
        try await pending.markTerminalFailure(
            clientOperationID: operation.operation.id, errorDescription: "no", at: GameFixture.now
        )
        #expect(await viewModel.hasSettledDeletes)
        await viewModel.load()
        #expect(Set(viewModel.rounds.map(\.id)) == [mine.id, theirs.id, unseen.id])
    }

    @Test func aDeletedRoundLeavesTheSavedMapAlsoWhenTheMapCannotBeRead() async throws {
        let cache = FileGuessMySpotCache.inMemory()
        let deleted = round(sender: GameFixture.me, canDelete: true)
        let kept = round(sender: GameFixture.me, canDelete: true)
        await cache.saveHistory(
            history([deleted, kept]), ownerUserID: GameFixture.me, ticket: await cache.historyTicket()
        )
        // It answers the delete and has no map to read.
        let handler = GuessMySpotDeleteRoundOperationHandler(gateway: ScriptedGuessMySpotGateway(), cache: cache)
        let operation = try snapshot(
            .guessMySpotDeleteRound, GuessMySpotDeletePayload(roundID: deleted.id, createdAt: GameFixture.now),
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 1)
        )
        let context = syncContext(InMemoryPendingSyncOperationRepository())
        #expect(try await handler.send(operation, context: context) == .succeeded)
        #expect(await cache.document(ownerUserID: GameFixture.me).history?.rounds.map(\.id) == [kept.id])
    }

    // MARK: The memory map

    @Test func aGuessedRoundIsAPinFromTheGame() throws {
        var guessed = round(sender: GameFixture.partner, canDelete: false)
        guessed.placeName = "Bryggen, Bergen"
        guessed.placeCity = "Bergen"
        guessed.placeCountryCode = "NO"
        guessed.takenOn = "2024-06-12"
        let entry = try #require(GuessMySpotHistoryViewModel.memoryMapEntry(guessed))
        #expect(entry.kind == .guessMySpotRound)
        #expect(entry.title == "Bryggen, Bergen")
        #expect(entry.memoryDate == "2024-06-12")
        #expect(entry.place.city == "Bergen")
        #expect(entry.photoAssetID == guessed.photoMediaAssetID)

        var noSpot = guessed
        noSpot.spotLatitude = nil
        #expect(GuessMySpotHistoryViewModel.memoryMapEntry(noSpot) == nil)
    }

    @Test func roundsShowOnTheMapButNeverCountAsPlaces() throws {
        var guessed = round(sender: GameFixture.me, canDelete: false)
        guessed.placeCity = "Bergen"
        guessed.placeCountryCode = "NO"
        let entry = try #require(GuessMySpotHistoryViewModel.memoryMapEntry(guessed))
        let content = MemoriesMapContent(records: [], rounds: [entry])
        #expect(content.placed == [entry])
        #expect(content.placedMemories.isEmpty)
        #expect(content.totals == MemoryPlaceTotals(places: []))
    }

    // MARK: Fixtures

    private func round(sender: UUID, canDelete: Bool) -> RemoteGuessMySpotRound {
        var round = RemoteGuessMySpotRound(
            id: UUID(), roundNumber: 1, senderUserID: sender,
            guesserUserID: sender == GameFixture.me ? GameFixture.partner : GameFixture.me,
            photoMediaAssetID: UUID(), photoWidth: 4, photoHeight: 3,
            spotLatitude: bergen.latitude, spotLongitude: bergen.longitude, sentAt: GameFixture.now,
            guessedAt: GameFixture.now, canDelete: canDelete
        )
        round.guess = oslo
        return round
    }

    private func history(_ rounds: [RemoteGuessMySpotRound]) -> RemoteGuessMySpotHistory {
        let none = RemoteGuessMySpotGuesserRecord(guesses: 0, closestM: nil, averageM: nil)
        return RemoteGuessMySpotHistory(
            rounds: rounds,
            records: RemoteGuessMySpotRecords(
                sharedPoints: 0, myPoints: 0, partnerPoints: 0, mine: none, partner: none
            )
        )
    }
}
