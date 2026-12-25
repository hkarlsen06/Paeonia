import Foundation
import Observation

nonisolated extension RemoteExquisiteCorpseHistoryPage: GameHistoryListPage {
    var items: [RemoteExquisiteCorpseFigure] { figures }
    var nextCursor: Int? { nextBeforeFigureNumber }

    static func number(of figure: RemoteExquisiteCorpseFigure) -> Int {
        figure.number
    }
}

/// "Our creatures": every finished creature, with the "All" and "Starred"
/// filters. It shows what the Exquisite corpse cache holds first, so the screen
/// opens offline, then reads the server.
@Observable
final class ExquisiteCorpseHistoryViewModel {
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

    let drawings: GameHistoryDrawings

    nonisolated static let defaultPageSize = 30

    @ObservationIgnored private let dependencies: GamesDependencies
    @ObservationIgnored private let pageSize: Int
    @ObservationIgnored private var participants: GameParticipants
    @ObservationIgnored private var hasReadCache = false
    private var listings: [Filter: GameHistoryListing<RemoteExquisiteCorpseHistoryPage>] = [:]
    /// This person's reveal seen marks that wait to be sent. A creature they named
    /// shows its name from here until the server has it.
    private var pending = ExquisiteCorpsePendingWork.none

    init(
        dependencies: GamesDependencies,
        participants: GameParticipants = GameParticipants(),
        pageSize: Int = ExquisiteCorpseHistoryViewModel.defaultPageSize
    ) {
        self.dependencies = dependencies
        self.participants = participants
        self.pageSize = pageSize
        drawings = GameHistoryDrawings(store: dependencies.drawingStore, transfer: dependencies.drawingTransfer)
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
            pending = .none
            hasReadCache = false
        }
    }

    // MARK: - What the screen shows

    private func listing(_ filter: Filter) -> GameHistoryListing<RemoteExquisiteCorpseHistoryPage> {
        listings[filter] ?? GameHistoryListing()
    }

    /// The loaded creatures of a filter, with a name that waits to be sent applied.
    private func figures(_ filter: Filter) -> [RemoteExquisiteCorpseFigure] {
        listing(filter).items.map(pending.applyingQueuedName(to:))
    }

    /// The creatures of the selected filter, newest first. "Starred" shows the
    /// creatures this person favorited, with unsent changes applied: one that was
    /// just unstarred leaves the list, and one that was just starred joins it.
    var visibleFigures: [RemoteExquisiteCorpseFigure] {
        switch filter {
        case .all:
            return figures(.all)
        case .starred:
            var byID: [UUID: RemoteExquisiteCorpseFigure] = [:]
            for figure in figures(.all) + figures(.starred) {
                byID[figure.id] = figure
            }
            return byID.values
                .filter { isFavorite($0) }
                .sorted { $0.number > $1.number }
        }
    }

    /// Whether this person starred the creature, with their unsent changes applied.
    func isFavorite(_ figure: RemoteExquisiteCorpseFigure) -> Bool {
        dependencies.favorites.isFavorite(.corpseFigure(figure.id))
    }

    var phase: Phase {
        let current = listing(filter)
        if current.hasLoaded {
            return .loaded
        }
        // The starred read failed, but the cached "All" list and the favorites still tell which are starred.
        if filter == .starred, current.failure != nil, listing(.all).hasLoaded {
            return .loaded
        }
        return current.failure.map(Phase.failed) ?? .loading
    }

    var isEmpty: Bool {
        phase == .loaded && visibleFigures.isEmpty && !hasMore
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

    /// The couple has no finished creature, as far as this phone knows.
    var hasNoCreatures: Bool {
        let all = listing(.all)
        return all.hasLoaded && all.items.isEmpty
    }

    /// How many creatures the couple has finished. Creatures are numbered from 1 in
    /// the order they finish, so the newest number is the count. Zero until the
    /// list has loaded.
    var creatureCount: Int {
        listing(.all).items.first?.number ?? 0
    }

    func figure(withID figureID: UUID) -> RemoteExquisiteCorpseFigure? {
        (figures(.all) + figures(.starred)).first { $0.id == figureID }
    }

    func makeDetail(figureID: UUID) -> ExquisiteCorpseHistoryDetailViewModel? {
        figure(withID: figureID).map(makeDetail(figure:))
    }

    func makeDetail(figure: RemoteExquisiteCorpseFigure) -> ExquisiteCorpseHistoryDetailViewModel {
        ExquisiteCorpseHistoryDetailViewModel(figure: figure, participants: participants, drawings: drawings)
    }

    /// A finished figure for the detail screen: from the loaded lists or the cache when they
    /// hold it, otherwise from the server. A saved or searched creature may not be in either,
    /// for example right after a launch. Nil when the couple has no such figure. Throws when
    /// the figure is not on the phone and the read failed.
    func loadFigure(id figureID: UUID) async throws -> RemoteExquisiteCorpseFigure? {
        if let known = figure(withID: figureID) { return known }
        await readCache()
        if let cached = figure(withID: figureID) { return cached }
        guard let userID = currentUserID else { return nil }
        let fetched = try await dependencies.exquisiteCorpseGateway.loadExquisiteCorpseFigure(figureID: figureID)
        guard !Task.isCancelled, currentUserID == userID else { return nil }
        return fetched.map(pending.applyingQueuedName(to:))
    }

    // MARK: - Reading

    /// Shows the cache, then reads the first page of the selected filter from the
    /// server. A failed read keeps what is on screen.
    func refresh() async {
        await readQueuedNames()
        await readCache()
        await fetchFirstPage(filter)
    }

    func retry() async {
        await refresh()
    }

    private func readQueuedNames() async {
        guard let userID = currentUserID,
              let work = await ExquisiteCorpsePendingWork.load(
                  from: dependencies.pendingOperationStore,
                  ownerUserID: userID
              ),
              currentUserID == userID
        else { return }
        pending = work
    }

    private func readCache() async {
        guard !hasReadCache, let userID = currentUserID else { return }
        hasReadCache = true
        let document = await dependencies.exquisiteCorpseCache.document(ownerUserID: userID)
        guard currentUserID == userID else { return }
        if let page = document.history, !listing(.all).hasLoaded {
            var cached = listing(.all)
            cached.refresh(with: page, pageSize: pageSize)
            listings[.all] = cached
        }
    }

    private func fetchFirstPage(_ filter: Filter) async {
        guard let userID = currentUserID else { return }
        do {
            let page = try await dependencies.exquisiteCorpseGateway.loadExquisiteCorpseHistory(
                starredOnly: filter == .starred,
                beforeFigureNumber: nil,
                limit: pageSize
            )
            guard !Task.isCancelled, currentUserID == userID else { return }
            var fresh = listing(filter)
            fresh.refresh(with: page, pageSize: pageSize)
            listings[filter] = fresh
            if filter == .all {
                await dependencies.exquisiteCorpseCache.saveHistoryFirstPage(page, ownerUserID: userID)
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
            let page = try await dependencies.exquisiteCorpseGateway.loadExquisiteCorpseHistory(
                starredOnly: filter == .starred,
                beforeFigureNumber: cursor,
                limit: pageSize
            )
            guard currentUserID == userID else { return }
            listings[filter, default: GameHistoryListing()].append(page)
            listings[filter]?.isLoadingMore = false
        } catch {
            guard currentUserID == userID else { return }
            listings[filter]?.isLoadingMore = false
            // A cancelled read says nothing about the network. The next cell that
            // appears asks again.
            listings[filter]?.loadMoreFailed = !error.isCancellation
        }
    }
}
