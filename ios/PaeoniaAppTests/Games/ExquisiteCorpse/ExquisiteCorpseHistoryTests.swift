import Foundation
import Testing
@testable import PaeoniaApp

/// "Our creatures": paging, the filters, the cache and the favorites.
@MainActor
struct ExquisiteCorpseHistoryTests {
    private typealias Fixture = ExquisiteCorpseFixture

    private let environment = ExquisiteCorpseTestEnvironment(state: nil)
    private let gateway = ScriptedExquisiteCorpseGateway()
    /// Creatures 10, 7 and 4 are starred.
    private let starredIDs = Set([10, 7, 4].map(Fixture.figureID))
    private let favorites: FavoritesStore

    init() {
        favorites = FavoritesStore.preloaded(
            ownerUserID: Fixture.me,
            favorites: Set([10, 7, 4].map(Fixture.figureID)).map {
                FavoriteRef(target: .corpseFigure($0), createdAt: Fixture.now)
            }
        )
    }

    /// Twelve finished creatures, newest first.
    private func figures() -> [RemoteExquisiteCorpseFigure] {
        (1...12).reversed().map { Fixture.figure($0, revealSeen: true) }
    }

    private func makeHistory(
        pageSize: Int = 30,
        figures: [RemoteExquisiteCorpseFigure]? = nil
    ) -> ExquisiteCorpseHistoryViewModel {
        gateway.setFigures(figures ?? self.figures())
        gateway.setStarred(starredIDs)
        var dependencies = environment.dependencies(withRoom: false)
        dependencies.exquisiteCorpseGateway = gateway
        dependencies.favorites = favorites
        return ExquisiteCorpseHistoryViewModel(
            dependencies: dependencies,
            participants: ExquisiteCorpseTestEnvironment.participants,
            pageSize: pageSize
        )
    }

    // MARK: Reading

    @Test func theFirstPageIsKeptForTheNextOpen() async {
        let first = makeHistory(pageSize: 5)
        await first.refresh()

        // The next open is offline.
        let second = makeHistory(pageSize: 5)
        gateway.setFailing(true)
        await second.refresh()

        #expect(second.phase == .loaded)
        #expect(second.visibleFigures.map(\.number) == [12, 11, 10, 9, 8])
        #expect(second.creatureCount == 12)
    }

    @Test func aFailedReadKeepsTheListOnScreen() async {
        let history = makeHistory(pageSize: 5)
        await history.refresh()
        gateway.setFailing(true)

        await history.refresh()

        #expect(history.phase == .loaded)
        #expect(history.visibleFigures.count == 5)
    }

    // MARK: Paging

    @Test func olderPagesLoadUntilTheEnd() async throws {
        let history = makeHistory(pageSize: 5)
        await history.refresh()

        await history.loadMoreIfNeeded()
        #expect(history.visibleFigures.count == 10)
        #expect(history.hasMore)

        await history.loadMoreIfNeeded()
        #expect(history.visibleFigures.map(\.number) == Array((1...12).reversed()))
        #expect(!history.hasMore)
        #expect(gateway.requests.map(\.beforeFigureNumber) == [nil, 8, 3])
    }

    @Test func aFailedPageShowsRetryAndTheNextTryAddsTheCreatures() async throws {
        let history = makeHistory(pageSize: 5)
        await history.refresh()
        gateway.setFailing(true)

        await history.loadMoreIfNeeded()
        #expect(history.loadMoreFailed)
        #expect(history.visibleFigures.count == 5)

        // Scrolling near the end again does not ask a second time until the person does.
        await history.loadMoreIfNeeded()
        #expect(gateway.requests.count == 2)

        gateway.setFailing(false)
        await history.retryLoadMore()
        #expect(!history.loadMoreFailed)
        #expect(history.visibleFigures.count == 10)
    }

    @Test func refreshingAfterScrollingKeepsTheOlderCreatures() {
        var listing = GameHistoryListing<RemoteExquisiteCorpseHistoryPage>()
        listing.refresh(with: page(before: nil, limit: 3), pageSize: 3)
        listing.append(page(before: 10, limit: 3))
        let cursor = listing.nextCursor
        #expect(listing.items.count == 6)

        listing.refresh(with: page(before: nil, limit: 3), pageSize: 3)

        #expect(listing.items.map(\.number) == [12, 11, 10, 9, 8, 7])
        #expect(listing.nextCursor == cursor)
    }

    @Test func refreshingStartsOverWhenTheNewPageDoesNotReachTheOlderCreatures() {
        var listing = GameHistoryListing<RemoteExquisiteCorpseHistoryPage>()
        listing.refresh(with: page(before: 10, limit: 3), pageSize: 3)
        listing.append(page(before: 7, limit: 3))
        #expect(listing.items.count == 6)

        let first = page(before: nil, limit: 2)
        listing.refresh(with: first, pageSize: 3)

        #expect(listing.items.map(\.number) == first.figures.map(\.number))
        #expect(listing.nextCursor == first.nextBeforeFigureNumber)
    }

    @Test func aCreatureNeverAppearsTwiceWhenPagesOverlap() {
        var listing = GameHistoryListing<RemoteExquisiteCorpseHistoryPage>()
        listing.refresh(with: page(before: nil, limit: 4), pageSize: 4)

        listing.append(page(before: 11, limit: 4))

        #expect(listing.items.map(\.number) == [12, 11, 10, 9, 8, 7])
    }

    private func page(before: Int?, limit: Int) -> RemoteExquisiteCorpseHistoryPage {
        ExquisiteCorpseDeveloperFixture.historyPage(from: figures(), starredOnly: false, before: before, limit: limit)
    }

    // MARK: Filters and stars

    @Test func theStarredFilterShowsOnlyMyStars() async {
        let history = makeHistory()
        history.filter = .starred

        await history.refresh()

        #expect(history.visibleFigures.map(\.number) == [10, 7, 4])
        #expect(gateway.requests.first?.starredOnly == true)
        #expect(!history.isEmpty)
    }

    @Test func aCreatureLeavesTheStarredListTheMomentItIsUnstarred() async throws {
        let history = makeHistory()
        history.filter = .starred
        await history.refresh()
        let first = try #require(history.visibleFigures.first)

        await favorites.setFavorite(false, target: .corpseFigure(first.id))

        #expect(!history.visibleFigures.contains { $0.id == first.id })
    }

    @Test func aCreatureStarredFromAllJoinsTheStarredList() async throws {
        let history = makeHistory()
        await history.refresh()
        history.filter = .starred
        await history.refresh()
        let unstarred = try #require(figures().first { !starredIDs.contains($0.id) })

        await favorites.setFavorite(true, target: .corpseFigure(unstarred.id))

        #expect(history.visibleFigures.contains { $0.id == unstarred.id })
        // Newest first, whichever list a creature came from.
        let numbers = history.visibleFigures.map(\.number)
        #expect(numbers == numbers.sorted(by: >))
    }

    @Test func offlineTheStarredFilterFallsBackToTheCachedList() async {
        let first = makeHistory(pageSize: 12)
        await first.refresh()

        let second = makeHistory(pageSize: 12)
        gateway.setFailing(true)
        second.filter = .starred
        await second.refresh()

        #expect(second.phase == .loaded)
        #expect(second.visibleFigures.map(\.number) == [10, 7, 4])
    }

    // MARK: Names and the detail

    @Test func aNewIdentityClearsTheList() async {
        let history = makeHistory()
        await history.refresh()
        #expect(history.creatureCount == 12)

        history.configure(participants: GameParticipants(currentUserID: Fixture.partner, coupleID: Fixture.couple))

        #expect(history.creatureCount == 0)
        #expect(history.phase == .loading)
    }
}
