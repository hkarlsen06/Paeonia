import Foundation
import Observation

/// The Search screen's state. Everything is searched on the phone, so results show as the person
/// types, work offline, and what they type never leaves the phone. The phone may not hold all of
/// the couple's history (`historyIsPartial`), and the screen says so.
@Observable
final class SearchViewModel {
    enum Phase: Equatable {
        /// Nothing worth searching for has been typed.
        case idle
        case searching
        case finished
    }

    var query = "" {
        didSet {
            // A trailing space or a change of case searches for the same words.
            if SearchQuery(query).words != words { restart() }
        }
    }

    private(set) var results = SearchResults.empty
    private(set) var phase = Phase.idle
    /// Some chats, answers or Story Chain stories may be missing from this phone, so a search
    /// can miss them.
    private(set) var historyIsPartial = false
    /// The words to mark in the results.
    private(set) var words: [String] = []

    @ObservationIgnored private var content = SearchLocalContent()
    /// True from `begin` until `end`. A reload that finishes after the screen closed is dropped,
    /// so private content never comes back into a closed Search.
    @ObservationIgnored private var isOpen = false
    /// False until the phone's content has loaded. A search typed before then waits for it, so
    /// the screen does not say "No matches" while it reads.
    @ObservationIgnored private var hasContent = false
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var loadRevision = 0

    init() {}

    /// Clears the last search, types `query` in, and loads what the phone searches. Call it when
    /// the screen opens.
    func begin(query: String = "", loadContent: @MainActor () async -> SearchLocalContent) async {
        isOpen = true
        hasContent = false
        clear()
        self.query = query
        await refreshContent(loadContent: loadContent)
    }

    /// Drops the search and the copies of private content. Call it when the screen closes.
    func end() {
        isOpen = false
        hasContent = false
        clear()
        query = ""
        content = SearchLocalContent()
        historyIsPartial = false
    }

    /// Reads what the phone holds again and runs the current search on it. Something the partner
    /// deleted while Search is open then stops matching.
    func refreshContent(loadContent: @MainActor () async -> SearchLocalContent) async {
        guard isOpen else { return }
        loadRevision += 1
        let revision = loadRevision
        let fresh = await loadContent()
        guard isOpen, revision == loadRevision, !Task.isCancelled else { return }
        apply(fresh)
    }

    private func apply(_ loaded: SearchLocalContent) {
        content = loaded
        hasContent = true
        historyIsPartial = loaded.historyIsPartial
        // The person may have typed while the content loaded.
        if SearchQuery(query).isSearchable { restart() }
    }

    /// Discard chat matches before reloading. An old search or an overlapping
    /// content read cannot put an unavailable message back on screen.
    func observeContentChanges(ownerUserID: UUID?, loadContent: @MainActor () async -> SearchLocalContent) async {
        for await change in LocalStoreChanges.changes(in: .memories, .threadChat) {
            guard !Task.isCancelled else { return }
            if change.domain == .threadChat {
                if let owner = change.ownerUserID, owner != ownerUserID { continue }
                searchTask?.cancel()
                content.chats = []
                results = SearchResults(results.all.filter { $0.kind != .message })
            }
            await refreshContent(loadContent: loadContent)
        }
    }

    private func clear() {
        searchTask?.cancel()
        results = .empty
        words = []
        phase = .idle
    }

    private func restart() {
        searchTask?.cancel()
        let parsed = SearchQuery(query)
        words = parsed.words
        guard parsed.isSearchable else {
            clear()
            return
        }
        // Earlier matches that still contain every word stay until the new ones arrive, so the
        // list does not empty and jump on each letter.
        results = SearchResults(results.all.filter { Self.contains(parsed.words, $0) })
        phase = .searching
        guard hasContent else { return }
        let snapshot = content
        searchTask = Task { [weak self] in
            await self?.run(parsed, content: snapshot)
        }
    }

    private func run(_ query: SearchQuery, content: SearchLocalContent) async {
        let found = await Task.detached(priority: .userInitiated) {
            LocalContentSearch.search(query, in: content)
        }.value
        guard !Task.isCancelled else { return }
        results = SearchResults(found)
        phase = .finished
    }

    private static func contains(_ words: [String], _ result: SearchResult) -> Bool {
        let text = [result.title, result.detail, result.label].compactMap(\.self).joined(separator: "\n")
        return SearchText.containsEveryWord(words, in: text)
    }
}

extension SearchViewModel {
    /// The production model. It needs no connection, because nothing it searches leaves the phone.
    static func live() -> SearchViewModel {
        SearchViewModel()
    }
}
