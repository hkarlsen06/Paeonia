import Foundation
import Observation

/// The Search screen's state. Everything is searched on the phone, so results show as the person
/// types, work offline, and what they type never leaves the phone. The phone's copies stop at some
/// point back in time. What earlier searches read before that (`OlderHistory`) comes from the archive,
/// and typing starts reading what is new or changed there. The screen says so while that runs, and when
/// some of it could not be read. While Search is open the phone also looks at the couple's photos, so
/// that a search finds what is in them.
@Observable
final class SearchViewModel {
    enum Phase: Equatable {
        /// Nothing worth searching for has been typed.
        case idle
        case searching
        case finished
    }

    /// What the search looks through.
    struct Source {
        /// Everything the phone holds, with the older history read so far.
        let load: @MainActor (OlderHistory) async -> SearchLocalContent
        /// What earlier searches read of what comes before the phone's copies.
        var archived: (@MainActor () async -> OlderHistory)?
        /// Asks the server what the phone can't know when Search opens: whether this person still says yes
        /// to the private topics, which `load` leaves out until then, and which rounds of Guess my spot
        /// there are. True when `load` may have more after it.
        var catchUp: (@MainActor () async -> Bool)?
        /// Reads what comes before the phone's copies. Nil when there is nowhere to read it from.
        var readOlder: (@MainActor () async -> AsyncStream<OlderHistory>?)?
        /// Looks at the photos the phone has not looked at yet. Each element says that `load` has more.
        var readPhotos: (@MainActor ([CouplePhoto]) async -> AsyncStream<Void>)?
    }

    var query = "" {
        didSet {
            // A change of case or an extra space searches for the same words.
            if SearchQuery(query) != searched { restart() }
        }
    }

    private(set) var results = SearchResults.empty
    private(set) var phase = Phase.idle
    /// Some chats, answers or Story Chain stories may be missing, so a search can miss them.
    private(set) var historyIsPartial = false
    /// Older history is on its way, and may bring better matches.
    private(set) var isReadingOlder = false

    @ObservationIgnored private var searched = SearchQuery("")
    @ObservationIgnored private var library = SearchLibrary.empty
    @ObservationIgnored private var older = OlderHistory.none
    @ObservationIgnored private var source: Source?
    /// False until the phone's content has loaded. A search typed before then waits for it, so
    /// the screen does not say "No matches" while it reads.
    @ObservationIgnored private var hasContent = false
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var catchUpTask: Task<Bool, Never>?
    @ObservationIgnored private var olderTask: Task<Void, Never>?
    @ObservationIgnored private var photoTask: Task<Void, Never>?
    @ObservationIgnored private var loadRevision = 0
    @ObservationIgnored private var openings = 0
    /// The search a result was opened from, for the next time Search opens.
    @ObservationIgnored private var leftOff: (query: String, until: ContinuousClock.Instant)?

    /// How long the typing has to rest before older history is read.
    private static let olderDelay = Duration.milliseconds(400)
    /// How long a search waits for somebody to come back from the wrong result.
    private static let leftOffLifetime = Duration.seconds(300)

    /// Clears the last search, types `query` in, and loads what the phone searches. Call it when
    /// the screen opens. Without a query, it goes on with the search a result was just opened from.
    func begin(query: String = "", source: Source) async {
        self.source = source
        openings += 1
        let opening = openings
        hasContent = false
        clear()
        if query.isEmpty, let leftOff, leftOff.until > .now {
            self.query = leftOff.query
        } else {
            self.query = query
        }
        leftOff = nil
        catchUpTask = source.catchUp.map { catchUp in Task { await catchUp() } }
        await refreshContent()
        // The phone's own copies are quicker to read, so they are searched first.
        let archived = await source.archived?() ?? .none
        guard self.source != nil, opening == openings else { return }
        if older.coupleID == nil, archived.coupleID != nil {
            older = archived
            await refreshContent()
        }
        if await catchUpTask?.value == true {
            guard self.source != nil, opening == openings else { return }
            await refreshContent()
        }
        guard self.source != nil, opening == openings else { return }
        // Not before that, because what is known about a photo that `load` leaves out is forgotten.
        readPhotos()
    }

    /// Drops the search and the copies of private content. Call it when the screen closes.
    func end() {
        source = nil
        hasContent = false
        catchUpTask?.cancel()
        catchUpTask = nil
        olderTask?.cancel()
        olderTask = nil
        photoTask?.cancel()
        photoTask = nil
        isReadingOlder = false
        clear()
        query = ""
        library = .empty
        older = .none
        historyIsPartial = false
    }

    /// Somebody who opens a match and finds it is the wrong one comes back to the same search.
    func keepForReturn() {
        leftOff = (query, .now + Self.leftOffLifetime)
    }

    /// Reads what the phone holds again and runs the current search on it. Something the partner
    /// deleted while Search is open then stops matching.
    func refreshContent() async {
        guard let source else { return }
        loadRevision += 1
        let revision = loadRevision
        let content = await source.load(older)
        let fresh = await Task.detached(priority: .userInitiated) { SearchLibrary(content) }.value
        // A reload that finishes after the screen closed is dropped, so private content never comes
        // back into a closed Search.
        guard self.source != nil, revision == loadRevision, !Task.isCancelled else { return }
        library = fresh
        hasContent = true
        historyIsPartial = content.historyIsPartial
        // The person may have typed while the content loaded.
        if SearchQuery(query).isSearchable { restart() }
    }

    /// Discard chat matches before reloading. An old search or an overlapping
    /// content read cannot put an unavailable message back on screen.
    func observeContentChanges(ownerUserID: UUID?) async {
        for await change in LocalStoreChanges.changes(
            in: .memories, .threadChat, .topics, .mail, .coupleDates, .dailyChallenge
        ) {
            guard !Task.isCancelled else { return }
            if let owner = change.ownerUserID, owner != ownerUserID { continue }
            if change.domain == .threadChat {
                searchTask?.cancel()
                library = .empty
                hasContent = false
                results = SearchResults(ranked: results.all.filter { $0.kind != .message })
            }
            await refreshContent()
        }
    }

    private func clear() {
        searchTask?.cancel()
        searched = SearchQuery("")
        results = .empty
        phase = .idle
    }

    private func restart() {
        searchTask?.cancel()
        let typed = SearchQuery(query)
        guard typed.isSearchable else {
            clear()
            return
        }
        searched = typed
        // The earlier matches stay until the new ones arrive, so the list does not empty and jump
        // on each letter.
        phase = .searching
        readOlder()
        guard hasContent else { return }
        let library = library
        searchTask = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { library.search(typed) }.value
            guard !Task.isCancelled else { return }
            self?.results = found
            self?.phase = .finished
        }
    }

    /// Once per opening, when somebody searches for something. What they typed is not part of it.
    private func readOlder() {
        guard olderTask == nil, let read = source?.readOlder else { return }
        isReadingOlder = true
        olderTask = Task { [weak self] in
            try? await Task.sleep(for: Self.olderDelay)
            _ = await self?.catchUpTask?.value
            guard !Task.isCancelled, let pages = await read() else {
                if !Task.isCancelled { self?.isReadingOlder = false }
                return
            }
            for await page in pages {
                guard !Task.isCancelled else { return }
                self?.older = page
                await self?.refreshContent()
            }
            guard !Task.isCancelled else { return }
            self?.isReadingOlder = false
            self?.readPhotos()
        }
    }

    /// Goes through the photos of everything a search can find now. After older history came in, that
    /// is more of them.
    private func readPhotos() {
        guard hasContent, let read = source?.readPhotos else { return }
        photoTask?.cancel()
        photoTask = Task { [weak self, photos = library.photos] in
            for await _ in await read(photos) {
                guard !Task.isCancelled else { return }
                await self?.refreshContent()
            }
        }
    }
}
