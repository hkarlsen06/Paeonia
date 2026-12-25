import Foundation
import Observation

nonisolated extension RemoteStoryChainHistoryPage: GameHistoryListPage {
    var items: [RemoteStoryChainHistoryItem] { stories }
    var nextCursor: Int? { nextBeforeStoryNumber }

    static func number(of story: RemoteStoryChainHistoryItem) -> Int {
        story.storyNumber
    }
}

/// "Our stories": every finished story with the "All" and "Starred" filters. It
/// shows what the Story Chain cache holds first, so the screen opens offline,
/// then reads the server.
@Observable
final class StoryChainHistoryViewModel {
    enum Filter: Hashable, CaseIterable {
        case all
        case starred
    }

    enum Phase: Equatable {
        /// Nothing to show yet and the first read has not finished.
        case loading
        case loaded
        /// Nothing cached and the first read failed.
        case failed(PaeoniaFailure)
    }

    var filter: Filter = .all

    nonisolated static let defaultPageSize = 30

    @ObservationIgnored private let dependencies: GamesDependencies
    @ObservationIgnored private let pageSize: Int
    @ObservationIgnored private var participants: GameParticipants
    @ObservationIgnored private var hasReadCache = false
    private var listings: [Filter: GameHistoryListing<RemoteStoryChainHistoryPage>] = [:]

    init(
        dependencies: GamesDependencies,
        participants: GameParticipants = GameParticipants(),
        pageSize: Int = StoryChainHistoryViewModel.defaultPageSize
    ) {
        self.dependencies = dependencies
        self.participants = participants
        self.pageSize = pageSize
    }

    var currentUserID: UUID? {
        participants.currentUserID
    }

    var partnerName: String {
        participants.partnerName
    }

    /// Names who is playing. Safe to call again when the names load. A change of
    /// user or couple clears what was loaded.
    func configure(participants newParticipants: GameParticipants) {
        let identityChanged = participants.currentUserID != newParticipants.currentUserID
            || participants.coupleID != newParticipants.coupleID
        participants = newParticipants
        if identityChanged {
            listings = [:]
            hasReadCache = false
        }
    }

    // MARK: - What the screen shows

    private func listing(_ filter: Filter) -> GameHistoryListing<RemoteStoryChainHistoryPage> {
        listings[filter] ?? GameHistoryListing()
    }

    /// Whether this person starred the story, with their unsent changes applied.
    func isFavorite(_ item: RemoteStoryChainHistoryItem) -> Bool {
        dependencies.favorites.isFavorite(.storyChainStory(item.id))
    }

    /// The stories of `filter`, newest first. "Starred" shows the stories this
    /// person favorited, with unsent changes applied: a story that was just
    /// unstarred leaves the list, and one that was just starred joins it.
    func items(for filter: Filter) -> [RemoteStoryChainHistoryItem] {
        switch filter {
        case .all:
            return listing(.all).items
        case .starred:
            var byID: [UUID: RemoteStoryChainHistoryItem] = [:]
            for item in listing(.all).items + listing(.starred).items {
                byID[item.id] = item
            }
            return byID.values
                .filter { isFavorite($0) }
                .sorted { $0.storyNumber > $1.storyNumber }
        }
    }

    /// The stories of the selected filter.
    var visibleItems: [RemoteStoryChainHistoryItem] {
        items(for: filter)
    }

    var phase: Phase {
        let current = listing(filter)
        if current.hasLoaded {
            return .loaded
        }
        // The starred read failed, but the cached "All" list still tells which are starred.
        if filter == .starred, current.failure != nil, listing(.all).hasLoaded {
            return .loaded
        }
        return current.failure.map(Phase.failed) ?? .loading
    }

    var isEmpty: Bool {
        phase == .loaded && visibleItems.isEmpty && !hasMore
    }

    var hasMore: Bool {
        listing(filter).hasMore
    }

    var isLoadingMore: Bool {
        listing(filter).isLoadingMore
    }

    var loadMoreFailed: Bool {
        listing(filter).loadMoreFailed
    }

    /// The couple has no finished story at all, as far as this phone knows.
    var hasNoStories: Bool {
        let all = listing(.all)
        return all.hasLoaded && all.items.isEmpty
    }

    // MARK: - Reading

    /// Shows the cache, then reads the first page of the selected filter from
    /// the server. A failed read keeps what is on screen.
    func refresh() async {
        await readCache()
        await fetchFirstPage(filter)
    }

    func retry() async {
        await refresh()
    }

    private func readCache() async {
        guard !hasReadCache, let userID = currentUserID else { return }
        hasReadCache = true
        let document = await dependencies.storyChainCache.document(ownerUserID: userID)
        guard currentUserID == userID else { return }
        if let page = document.historyFirstPage, !listing(.all).hasLoaded {
            var cached = listing(.all)
            cached.refresh(with: page, pageSize: pageSize)
            listings[.all] = cached
        }
    }

    private func fetchFirstPage(_ filter: Filter) async {
        guard let userID = currentUserID else { return }
        do {
            let page = try await dependencies.storyChainGateway.loadStoryChainHistory(
                starredOnly: filter == .starred,
                beforeStoryNumber: nil,
                limit: pageSize
            )
            guard !Task.isCancelled, currentUserID == userID else { return }
            var fresh = listing(filter)
            fresh.refresh(with: page, pageSize: pageSize)
            listings[filter] = fresh
            if filter == .all {
                await dependencies.storyChainCache.saveHistoryFirstPage(page, ownerUserID: userID)
            }
        } catch {
            guard !error.isCancellation, currentUserID == userID else { return }
            // A failed read keeps the list that is on screen. Only a screen with
            // nothing to show says the read failed.
            listings[filter, default: GameHistoryListing()].failure = PaeoniaFailure(error)
        }
    }

    // MARK: - Paging

    /// Loads the next page as the list nears its end. After a failure the retry row is the only
    /// way to try again, so scrolling doesn't keep re-sending a request that just failed.
    func loadMoreIfNeeded() async {
        guard !loadMoreFailed else { return }
        await loadMore()
    }

    func retryLoadMore() async {
        await loadMore()
    }

    private func loadMore() async {
        let filter = filter
        guard let userID = currentUserID else { return }
        var current = listing(filter)
        guard let cursor = current.nextCursor, !current.isLoadingMore else { return }
        current.isLoadingMore = true
        current.loadMoreFailed = false
        listings[filter] = current
        do {
            let page = try await dependencies.storyChainGateway.loadStoryChainHistory(
                starredOnly: filter == .starred,
                beforeStoryNumber: cursor,
                limit: pageSize
            )
            guard currentUserID == userID else { return }
            listings[filter, default: GameHistoryListing()].append(page)
            listings[filter]?.isLoadingMore = false
        } catch {
            guard currentUserID == userID else { return }
            listings[filter]?.isLoadingMore = false
            // A cancelled read says nothing about the network. The next row that
            // appears asks again.
            listings[filter]?.loadMoreFailed = !error.isCancellation
        }
    }

    // MARK: - One story

    /// A finished story for the detail screen: from the cached state when it
    /// holds the story, otherwise from the server. Nil when the couple has no such
    /// story. Throws when the story is not cached and the read failed.
    func loadStory(id: UUID) async throws -> RemoteStoryChainStory? {
        guard let userID = currentUserID else { return nil }
        let document = await dependencies.storyChainCache.document(ownerUserID: userID)
        let cached = [document.state?.currentStory, document.state?.previousStory]
            .compactMap(\.self)
            .first { $0.id == id && $0.state == .finished }
        if let cached {
            return cached
        }
        guard let story = try await dependencies.storyChainGateway.loadStory(id: id),
              !Task.isCancelled, currentUserID == userID
        else { return nil }
        return story
    }
}
