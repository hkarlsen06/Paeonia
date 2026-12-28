import Foundation
import Testing
@testable import PaeoniaApp

/// What a game's server refused is the person's own, and only the person's own phone has it.
extension LocalPrivacyPurgeTests {
    /// A word the server refused, not back in the field yet when a purge runs. The app has been closed since.
    @Test(arguments: LocalPrivacyPurgeTests.everyPurgeScope)
    func refusedMindMeldWordsWaitOutALapseButNotTheEndOfTheCouple(scope: LocalPrivacyPurgeScope) async throws {
        let directory = URL.temporaryDirectory.appending(path: "GamePurge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = directory.appending(path: "game")
        let me = GameFixture.me
        let game = MindMeldFixtures()
        let open = game.open(1)
        let shared = game.state(current: game.game(rounds: [open]))
        let anotherCouple = RemoteMindMeldState(
            userID: me, partnerUserID: GameFixture.partner, coupleID: UUID(), dataEpoch: "",
            current: nil, previous: nil, stats: shared.stats
        )
        let refused = MindMeldRefusedWord(roundID: open.id, word: "ocean")
        let before = FileMindMeldCache(directoryURL: files)
        await before.saveState(shared, ownerUserID: me)
        await before.recordRefusedWord(refused, ownerUserID: me)

        // A launch that finds the lapse has read nothing of the game yet.
        let fixture = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(),
            memoryMediaURL: directory.appending(path: "memory"),
            mindMeld: FileMindMeldCache(directoryURL: files)
        )
        #expect(await fixture.purger.purge(ownerUserID: me, scope: scope) == .completed)

        let after = FileMindMeldCache(directoryURL: files)
        #expect(await after.document(ownerUserID: me).state == nil)
        // A screen that opens before the game is back has nowhere to put it.
        #expect(await after.takeRefusedWords(ownerUserID: me).isEmpty)
        await after.saveState(shared, ownerUserID: me)
        #expect(await after.takeRefusedWords(ownerUserID: me) == (scope == .relationshipAccessHidden ? [refused] : []))

        // Another couple never gets it.
        await after.recordRefusedWord(refused, ownerUserID: me)
        await after.hideSharedGame()
        await after.saveState(anotherCouple, ownerUserID: me)
        #expect(await after.document(ownerUserID: me).refusedWords.isEmpty)
    }

    /// A topic of their own the server refused, not back on the line yet when a purge runs.
    @Test(arguments: LocalPrivacyPurgeTests.everyPurgeScope)
    func refusedConsensioMovesWaitOutALapseButNotTheEndOfTheCouple(scope: LocalPrivacyPurgeScope) async throws {
        let directory = URL.temporaryDirectory.appending(path: "GamePurge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = directory.appending(path: "game")
        let game = ConsensioResolverTests()
        let me = game.me
        let shared = game.state(game: game.game(turn: me))
        let refused = ConsensioRefusedMove(
            roundID: UUID(),
            topic: .own(subject: "Cold swims", leftEnd: "Never", rightEnd: "Every day"),
            spot: 72
        )
        let before = FileConsensioCache(directoryURL: files)
        await before.saveState(shared, ownerUserID: me)
        await before.recordRefusedMove(refused, ownerUserID: me)

        // A launch that finds the lapse has read nothing of the game yet.
        let fixture = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(),
            memoryMediaURL: directory.appending(path: "memory"),
            consensio: FileConsensioCache(directoryURL: files)
        )
        #expect(await fixture.purger.purge(ownerUserID: me, scope: scope) == .completed)

        let after = FileConsensioCache(directoryURL: files)
        #expect(await after.document(ownerUserID: me).state == nil)
        // A screen that opens before the game is back has nowhere to put it.
        #expect(await after.takeRefusedMoves(ownerUserID: me).isEmpty)
        await after.saveState(shared, ownerUserID: me)
        #expect(await after.takeRefusedMoves(ownerUserID: me) == (scope == .relationshipAccessHidden ? [refused] : []))

        // Another couple never gets it.
        await after.recordRefusedMove(refused, ownerUserID: me)
        await after.hideSharedGame()
        await after.saveState(game.state(game: nil), ownerUserID: me)
        #expect(await after.document(ownerUserID: me).refusedMoves.isEmpty)
    }

    /// A photo and pin the server refused, not back on the check yet when a purge runs.
    @Test(arguments: LocalPrivacyPurgeTests.everyPurgeScope)
    func refusedGuessMySpotMovesWaitOutALapseButNotTheEndOfTheCouple(scope: LocalPrivacyPurgeScope) async throws {
        let directory = URL.temporaryDirectory.appending(path: "GamePurge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = directory.appending(path: "game")
        let game = GuessMySpotResolverTests()
        let me = game.me
        let shared = game.state(game: game.game(turn: me))
        let round = UUID()
        let refused = GuessMySpotRefusedMove(roundID: round, send: GuessMySpotSendPayload(
            details: GuessMySpotSendDetails(
                roundID: round, roundNumber: 1, spot: game.bergen, placeName: "Bergen", takenOn: nil
            ),
            coupleID: shared.coupleID, width: 4, height: 3,
            reserveOperation: SyncClientOperation(clientID: UUID(), clientSequence: 1, localCreatedAt: game.now),
            finalizeOperation: SyncClientOperation(clientID: UUID(), clientSequence: 2, localCreatedAt: game.now),
            createdAt: game.now
        ))
        let before = FileGuessMySpotCache(directoryURL: files)
        await before.saveState(shared, ownerUserID: me)
        await before.recordRefusedMove(refused, ownerUserID: me)

        // A launch that finds the lapse has read nothing of the game yet.
        let fixture = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(),
            memoryMediaURL: directory.appending(path: "memory"),
            guessMySpot: FileGuessMySpotCache(directoryURL: files)
        )
        #expect(await fixture.purger.purge(ownerUserID: me, scope: scope) == .completed)

        let after = FileGuessMySpotCache(directoryURL: files)
        #expect(await after.document(ownerUserID: me).state == nil)
        // A screen that opens before the game is back has nowhere to put it.
        #expect(await after.document(ownerUserID: me).history == nil)
        await after.saveState(shared, ownerUserID: me)
        let back = await after.document(ownerUserID: me).refusedMoves
        #expect(back == (scope == .relationshipAccessHidden ? [refused] : []))

        // Another couple never gets it.
        await after.recordRefusedMove(refused, ownerUserID: me)
        await after.hideSharedGame()
        await after.saveState(game.state(game: nil), ownerUserID: me)
        #expect(await after.document(ownerUserID: me).refusedMoves.isEmpty)
    }

    /// A chili and note the server refused, not back on the box yet when a purge runs.
    @Test(arguments: LocalPrivacyPurgeTests.everyPurgeScope)
    func refusedPiccanteMovesWaitOutALapseButNotTheEndOfTheCouple(scope: LocalPrivacyPurgeScope) async throws {
        let directory = URL.temporaryDirectory.appending(path: "GamePurge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = directory.appending(path: "game")
        let shared = await DeveloperPiccanteFixture.state(for: .piccanteBiting)
        let me = shared.userID
        let game = try #require(shared.game)
        let anotherCouple = RemotePiccanteState(
            userID: me, coupleID: UUID(), partnerUserID: shared.partnerUserID, dataEpoch: ""
        )
        let refused = PiccanteMove(
            action: .hide, gameID: game.id, gameNumber: game.gameNumber, expectedVersion: game.version,
            tile: 5, note: "Breakfast in bed"
        )
        let before = PiccanteCache(directoryURL: files)
        await before.saveState(shared, ownerUserID: me)
        await before.refuse(refused, ownerUserID: me)

        // A launch that finds the lapse has read nothing of the game yet.
        let fixture = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(),
            memoryMediaURL: directory.appending(path: "memory"),
            piccante: PiccanteCache(directoryURL: files)
        )
        #expect(await fixture.purger.purge(ownerUserID: me, scope: scope) == .completed)

        let after = PiccanteCache(directoryURL: files)
        #expect(await after.document(ownerUserID: me).state == nil)
        // A screen that opens before the game is back has nowhere to put it.
        #expect(await after.takeRefused(ownerUserID: me).isEmpty)
        await after.saveState(shared, ownerUserID: me)
        #expect(await after.takeRefused(ownerUserID: me) == (scope == .relationshipAccessHidden ? [refused] : []))

        // Another couple never gets it.
        await after.refuse(refused, ownerUserID: me)
        await after.hideSharedGame()
        await after.saveState(anotherCouple, ownerUserID: me)
        #expect(await after.document(ownerUserID: me).refusedMoves.isEmpty)
    }
}
