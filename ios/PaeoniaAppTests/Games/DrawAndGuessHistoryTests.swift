import Foundation
import Testing
@testable import PaeoniaApp

extension ScriptedGamesGateway {
    struct HistoryRequest: Equatable {
        var starredOnly: Bool
        var beforeRoundNumber: Int?
        var limit: Int
    }
}

/// "Our drawings": paging, the filters, and the cache.
@MainActor
struct DrawAndGuessHistoryTests {
    private let environment = GamesTestEnvironment(state: nil)

    private var rounds: [RemoteDrawAndGuessHistoryRound] {
        DeveloperGamesFixture.historyRounds()
    }

    private func makeHistory(
        pageSize: Int = 30,
        rounds: [RemoteDrawAndGuessHistoryRound]? = nil
    ) -> DrawAndGuessHistoryViewModel {
        environment.gateway.setHistory(rounds ?? self.rounds)
        environment.gateway.setRecords(DeveloperGamesFixture.records)
        let starred = Set([11, 8, 5].map(DeveloperGamesFixture.historyRoundID))
        environment.gateway.setStarredRounds(starred)
        let favorites = FavoritesStore.preloaded(
            ownerUserID: GameFixture.me,
            favorites: starred.map { FavoriteRef(target: .gameRound($0), createdAt: GameFixture.now) }
        )
        return DrawAndGuessHistoryViewModel(
            dependencies: environment.dependencies(favorites: favorites),
            participants: GameFixture.participants,
            pageSize: pageSize
        )
    }

    // MARK: Reading

    @Test func theFirstPageAndTheRecordsLoadFromTheServer() async {
        let history = makeHistory(pageSize: 5)

        await history.refresh()

        #expect(history.phase == .loaded)
        #expect(history.visibleRounds.map(\.roundNumber) == [12, 11, 10, 9, 8])
        #expect(history.hasMore)
        #expect(history.myRecords?.userID == GameFixture.me)
        #expect(history.partnerRecords?.userID == GameFixture.partner)
        #expect(environment.gateway.historyRequests == [.init(starredOnly: false, beforeRoundNumber: nil, limit: 5)])
    }

    @Test func theFirstPageAndTheRecordsAreKeptForTheNextOpen() async {
        let first = makeHistory(pageSize: 5)
        await first.refresh()

        // The next open is offline.
        let second = makeHistory(pageSize: 5)
        environment.gateway.fail("history")
        environment.gateway.fail("records")
        await second.refresh()

        #expect(second.phase == .loaded)
        #expect(second.visibleRounds.map(\.roundNumber) == [12, 11, 10, 9, 8])
        #expect(second.myRecords == DeveloperGamesFixture.records.records(for: GameFixture.me))
    }

    // MARK: Paging

    @Test func olderPagesLoadUntilTheEnd() async throws {
        let history = makeHistory(pageSize: 5)
        await history.refresh()

        await history.loadMoreIfNeeded()
        #expect(history.visibleRounds.count == 10)
        #expect(history.hasMore)

        await history.loadMoreIfNeeded()
        #expect(history.visibleRounds.map(\.roundNumber) == Array((1...12).reversed()))
        #expect(!history.hasMore)
        #expect(environment.gateway.historyRequests.map(\.beforeRoundNumber) == [nil, 8, 3])
    }

    @Test func refreshingAfterScrollingKeepsTheOlderRounds() {
        var listing = GameHistoryListing<RemoteDrawAndGuessHistoryPage>()
        listing.refresh(with: DeveloperGamesFixture.historyPage(starredOnly: false, before: nil, limit: 3), pageSize: 3)
        listing.append(DeveloperGamesFixture.historyPage(starredOnly: false, before: 10, limit: 3))
        let cursor = listing.nextCursor
        #expect(listing.items.count == 6)

        listing.refresh(with: DeveloperGamesFixture.historyPage(starredOnly: false, before: nil, limit: 3), pageSize: 3)

        #expect(listing.items.map(\.roundNumber) == [12, 11, 10, 9, 8, 7])
        #expect(listing.nextCursor == cursor)
    }

    @Test func refreshingStartsOverWhenTheNewPageDoesNotReachTheOlderRounds() {
        var listing = GameHistoryListing<RemoteDrawAndGuessHistoryPage>()
        listing.refresh(with: DeveloperGamesFixture.historyPage(starredOnly: false, before: 10, limit: 3), pageSize: 3)
        listing.append(DeveloperGamesFixture.historyPage(starredOnly: false, before: 7, limit: 3))
        #expect(listing.items.count == 6)

        let first = DeveloperGamesFixture.historyPage(starredOnly: false, before: nil, limit: 2)
        listing.refresh(with: first, pageSize: 3)

        #expect(listing.items.map(\.roundNumber) == first.rounds.map(\.roundNumber))
        #expect(listing.nextCursor == first.nextBeforeRoundNumber)
    }

    @Test func aRoundNeverAppearsTwiceWhenPagesOverlap() {
        var listing = GameHistoryListing<RemoteDrawAndGuessHistoryPage>()
        listing.refresh(with: DeveloperGamesFixture.historyPage(starredOnly: false, before: nil, limit: 4), pageSize: 4)

        listing.append(DeveloperGamesFixture.historyPage(starredOnly: false, before: 11, limit: 4))

        #expect(listing.items.map(\.roundNumber) == [12, 11, 10, 9, 8, 7])
    }

    @Test func aRoundThePartnerJustFinishedJoinsTheOpenList() async {
        let history = makeHistory(pageSize: 5, rounds: rounds.filter { $0.roundNumber < 12 })
        await history.refresh()
        #expect(history.visibleRounds.map(\.roundNumber) == [11, 10, 9, 8, 7])

        let observing = Task { await history.observe() }
        let page = DeveloperGamesFixture.historyPage(starredOnly: false, before: nil, limit: 5)
        // The stream opens when the task starts, so push until the screen has it.
        for _ in 0..<200 where history.visibleRounds.first?.roundNumber != 12 {
            environment.gateway.emitLiveHistory(page)
            try? await Task.sleep(for: .milliseconds(10))
        }
        observing.cancel()

        #expect(history.visibleRounds.map(\.roundNumber) == [12, 11, 10, 9, 8])
    }

    // MARK: Filters and stars

    @Test func theStarredFilterShowsOnlyMyStars() async {
        let history = makeHistory()
        history.filter = .starred

        await history.refresh()

        let expected = [11, 8, 5]
        #expect(history.visibleRounds.map(\.roundNumber) == expected)
        #expect(environment.gateway.historyRequests.first?.starredOnly == true)
        #expect(!history.isEmpty)
    }
}
