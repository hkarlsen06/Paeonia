import Foundation

/// What a result is.
nonisolated enum SearchResultKind: Int, CaseIterable, Identifiable, Sendable {
    case memory
    case question
    case answer
    case message
    case story
    case storyChain
    case letter
    /// A countdown the couple added.
    case date
    /// A Guess my spot round.
    case spot
    // The kinds below come from the starred list only. A search does not find them.
    case drawing
    case round
    case creature

    var id: Int { rawValue }

    /// The tile symbol of a result whose kind has no photo to show.
    var systemImage: String {
        switch self {
        case .memory: "heart.fill"
        case .question: "questionmark.bubble.fill"
        case .answer: "text.quote"
        case .message: "bubble.left.fill"
        case .story: "circle.dashed"
        case .storyChain: "text.book.closed.fill"
        case .letter: "envelope.fill"
        case .date: "calendar"
        case .spot: "mappin.and.ellipse"
        case .drawing: "scribble"
        case .round: "pencil.and.scribble"
        case .creature: "pawprint.fill"
        }
    }
}

/// Where a tap on a result goes. `MainTabView+Search` opens each one.
nonisolated enum SearchDestination: Hashable, Sendable {
    case memory(UUID)
    /// A question's page with its answers and chat.
    case question(UUID)
    /// The same page, at one of its answers.
    case answer(question: UUID, answer: UUID)
    /// A topic, for an answer the partner has not answered yet. The question has no page until then.
    case topic(String)
    case story(UUID)
    /// A chat, at one of its messages.
    case message(ThreadChatSubject, UUID)
    case storyChain(UUID)
    case letter(UUID)
    /// The couple's countdowns.
    case dates
    case guessMySpotRound(UUID)
    // The destinations below come from the starred list only.
    /// A drawing from the widget. The Search sheet shows it large.
    case widgetDrawing(UUID)
    case drawAndGuessRound(UUID)
    case exquisiteCorpseFigure(UUID)
}

/// One match, with what its row shows. A result carries finished text so the row does no work.
nonisolated struct SearchResult: Identifiable, Hashable, Sendable {
    let kind: SearchResultKind
    /// The id of the matched row, so a list keeps a result's identity between searches.
    let key: UUID
    /// The first line: a memory's title, a question's wording, or the words someone wrote.
    let title: String?
    /// The second line, such as a memory's note or the question an answer belongs to.
    let detail: String?
    /// A topic's name, shown after the date.
    let label: String?
    let authorUserID: UUID?
    let date: Date?
    /// True when `date` is midnight UTC of a calendar day, which has no time zone. False for a moment.
    let dateIsCalendarDay: Bool
    let media: MediaReference?
    let mediaContext: MediaReadContext
    let destination: SearchDestination
    /// The words to mark in the lines.
    let words: Set<SearchWord>

    var id: String { "\(kind.rawValue)-\(key.uuidString)" }

    init(
        kind: SearchResultKind,
        key: UUID,
        title: String? = nil,
        detail: String? = nil,
        label: String? = nil,
        authorUserID: UUID? = nil,
        date: Date? = nil,
        dateIsCalendarDay: Bool = false,
        media: MediaReference? = nil,
        mediaContext: MediaReadContext = .init(.memory),
        destination: SearchDestination,
        words: Set<SearchWord> = []
    ) {
        self.kind = kind
        self.key = key
        self.title = title
        self.detail = detail
        self.label = label
        self.authorUserID = authorUserID
        self.date = date
        self.dateIsCalendarDay = dateIsCalendarDay
        self.media = media
        self.mediaContext = mediaContext
        self.destination = destination
        self.words = words
    }
}

/// The matches of one search, best first, and the sections the screen lists them in.
nonisolated struct SearchResults: Equatable, Sendable {
    enum Heading: Hashable, Sendable {
        /// The best few, whatever they are.
        case best
        /// Nothing has all of what was typed. These come nearest to it.
        case close
        case kind(SearchResultKind)
    }

    struct Section: Equatable, Identifiable, Sendable {
        let heading: Heading
        let results: [SearchResult]
        /// How many show before "Show all".
        let collapsedCount: Int

        var id: Heading { heading }
    }

    static let empty = SearchResults()

    let all: [SearchResult]
    let sections: [Section]

    init(ranked all: [SearchResult] = [], areClose: Bool = false) {
        self.all = all
        sections = areClose ? Self.closeSections(all) : Self.sections(all)
    }

    var isEmpty: Bool { all.isEmpty }

    func results(of kind: SearchResultKind) -> [SearchResult] {
        all.filter { $0.kind == kind }
    }

    private static let bestCount = 3
    private static let closeCount = 20

    private static func closeSections(_ all: [SearchResult]) -> [Section] {
        all.isEmpty ? [] : [Section(heading: .close, results: Array(all.prefix(closeCount)), collapsedCount: 10)]
    }

    /// The best few on top when there is more than one kind to look through, then the rest by kind,
    /// the kind with the best match first.
    private static func sections(_ all: [SearchResult]) -> [Section] {
        let hasBest = all.count > 5 && Set(all.map(\.kind)).count > 1
        let rest = hasBest ? Array(all.dropFirst(bestCount)) : all
        var kinds: [SearchResultKind] = []
        for result in rest where !kinds.contains(result.kind) { kinds.append(result.kind) }
        let byKind = Dictionary(grouping: rest, by: \.kind)
        let best = Section(heading: .best, results: Array(all.prefix(bestCount)), collapsedCount: bestCount)
        return (hasBest ? [best] : [])
            + kinds.map { Section(heading: .kind($0), results: byKind[$0] ?? [], collapsedCount: 5) }
    }
}
