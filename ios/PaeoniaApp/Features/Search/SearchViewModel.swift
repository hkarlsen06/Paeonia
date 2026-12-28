import Foundation
import Observation

/// The Search screen's state. Everything is searched on the phone, so results show as the person
/// types, work offline, and what they type never leaves the phone. The phone's copies stop at some
/// point back in time. What earlier searches read before that (`OlderHistory`) comes from the archive,
/// and typing starts reading what is new or changed there. The screen says so while that runs, and when
/// some of it could not be read. A chat that changes while Search is open is read again, and so is
/// everything that failed once the phone is back online, so that a message somebody took back leaves
/// Search without anyone opening the chat. While Search is open the phone also looks at the couple's photos, so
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
        /// Reads what comes before the phone's copies, and what changed in the chats. Nil when there is
        /// nowhere to read it from.
        var readOlder: (@MainActor (OlderHistoryPart) async -> AsyncStream<OlderHistory>?)?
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
    /// Tells `olderTask` that a chat changed.
    @ObservationIgnored private var chatChanges: AsyncStream<Void>.Continuation?
    @ObservationIgnored private var photoTask: Task<Void, Never>?
    @ObservationIgnored private var loadRevision = 0
    @ObservationIgnored private var openings = 0
    /// The search a result was opened from, for the next time Search opens.
    @ObservationIgnored private var leftOff: (query: String, until: ContinuousClock.Instant)?

    /// How long the typing has to rest before older history is read.
    private static let olderDelay = Duration.milliseconds(400)
    /// After reading, the phone rests this many times as long as that took before it reads the chats again.
    /// Comparing a chat of thousands of messages takes many requests, and the partner may be writing in it.
    private static let restsPerRead = 4
    private static let shortestRest = Duration.seconds(1)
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
        stopReadingOlder()
        photoTask?.cancel()
        photoTask = nil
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
                chatChanges?.yield()
            }
            await refreshContent()
        }
    }

    /// Reads again what a lost connection kept from being read. Coming back to the app counts too, because iOS
    /// breaks off a request while the app is away and says nothing about the network.
    func observeReconnects(of network: NetworkReconnectSignal = .shared) async {
        for await _ in network.reconnects() {
            guard !Task.isCancelled else { return }
            guard olderTask != nil else { continue }
            stopReadingOlder()
            readOlder(older.isComplete ? .chats : .everything)
            // The read that just stopped may have been bringing in what the phone holds.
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
        if olderTask == nil { readOlder(.everything) }
        guard hasContent else { return }
        let library = library
        searchTask = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { library.search(typed) }.value
            guard !Task.isCancelled else { return }
            self?.results = found
            self?.phase = .finished
        }
    }

    /// When somebody searches for something, once per opening. After that only the chats are read, each time
    /// one of them changed. What they typed is not part of it.
    private func readOlder(_ first: OlderHistoryPart) {
        guard source?.readOlder != nil else { return }
        isReadingOlder = first == .everything
        let (changes, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        chatChanges = continuation
        olderTask = Task { [weak self] in
            try? await Task.sleep(for: Self.olderDelay)
            _ = await self?.catchUpTask?.value
            var rest = await self?.read(first)
            for await _ in changes {
                guard let pause = rest else { return }
                try? await Task.sleep(for: pause)
                rest = await self?.read(.chats)
            }
        }
    }

    /// Returns how long to rest before the next read, or nil when there is nothing to read from any more.
    private func read(_ part: OlderHistoryPart) async -> Duration? {
        let start = ContinuousClock.now
        guard !Task.isCancelled else { return nil }
        guard let pages = await source?.readOlder?(part) else {
            if !Task.isCancelled { isReadingOlder = false }
            return nil
        }
        let wasComplete = older.isComplete
        for await var page in pages {
            guard !Task.isCancelled else { return nil }
            // Reading the chats says nothing about the rest, and brings no note about missing history.
            if part == .chats { page.isComplete = wasComplete }
            older = page
            await refreshContent()
        }
        guard !Task.isCancelled else { return nil }
        if part == .everything {
            isReadingOlder = false
            readPhotos()
        }
        return max(Self.shortestRest, start.duration(to: .now) * Self.restsPerRead)
    }

    private func stopReadingOlder() {
        olderTask?.cancel()
        olderTask = nil
        chatChanges = nil
        isReadingOlder = false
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
