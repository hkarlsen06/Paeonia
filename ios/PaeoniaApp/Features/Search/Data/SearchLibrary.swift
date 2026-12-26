import Foundation

/// Everything the couple shared that a search can find, ready to be searched: the words, meanings,
/// dates and authors in an index, and how each match shows. It lives in memory while Search is open.
///
/// It follows what the screens show:
/// - A partner's answer is in it only when the phone was allowed to read it.
/// - A question, its answers and its messages are in it only when the question's page can open,
///   which needs a round where both partners answered.
/// - A message on a memory or a story is in it only while that memory or story is on the phone.
/// - A letter's words are in it only once its recipient opened it, or for the one who wrote it.
/// - Messages taken back, still sending, failed or sent to view once, and calls, are never in it.
nonisolated struct SearchLibrary: Sendable {
    struct Item: Sendable {
        let entry: SearchEntry
        /// The row for a match, given the words of the texts that matched.
        let result: @Sendable (Set<SearchWord>) -> SearchResult
    }

    /// The most results of one kind.
    static let limitPerKind = 60

    private let items: [Item]
    private let index: SearchIndex
    private let people: SearchPeople

    static let empty = SearchLibrary(SearchLocalContent(), meanings: nil)

    init(_ content: SearchLocalContent, meanings: SearchMeanings? = .bundled, now: Date = .now) {
        items = Self.memories(content) + Self.stories(content) + Self.questionsAndAnswers(content)
            + Self.messages(content) + Self.storyChain(content) + Self.letters(content)
            + Self.countdowns(content, now: now)
        index = SearchIndex(items.map(\.entry), meanings: meanings)
        people = SearchPeople(me: content.people.own, partner: content.people.partner)
    }

    /// The matches, best first.
    func search(_ query: SearchQuery, now: Date = .now, calendar: Calendar = .current) -> SearchResults {
        guard query.isSearchable else { return .empty }
        let hits = index.search(
            query.text, hints: SearchHintReader(people: people, now: now, calendar: calendar),
            isTyping: query.endsInsideWord
        )
        var counts: [SearchResultKind: Int] = [:]
        var results: [SearchResult] = []
        for hit in hits {
            let result = items[hit.entry].result(hit.words)
            guard counts[result.kind, default: 0] < Self.limitPerKind else { continue }
            counts[result.kind, default: 0] += 1
            results.append(result)
        }
        return SearchResults(ranked: results, areClose: !hits.contains(where: \.hasEveryWord))
    }

    // MARK: - Memories and stories

    private static func memories(_ content: SearchLocalContent) -> [Item] {
        content.memories.map { memory($0.snapshot) }
    }

    private static func memory(_ memory: MemorySnapshot) -> Item {
        let notes = [memory.ownNote, memory.partnerNote].compactMap(\.self)
            .filter(\.isVisible).compactMap { $0.body?.trimmedNonEmpty }
        let pictures = memory.visibleMedia.compactMap { $0.accessibilityText?.trimmedNonEmpty }
        let place = memory.place?.nameAndCity
        let day = MemoryTimeline.parseLocalDate(memory.memoryDate)
        var fields = ([memory.title, place] + notes + pictures).compactMap(\.self).map { SearchEntry.Field($0) }
        fields += countryNames(of: memory.place).map { SearchEntry.Field($0, weight: 0.8) }
        let traits: [SearchHints.Trait?] = [
            .memory, memory.visibleMedia.isEmpty ? nil : .photo,
            memory.visibleMedia.contains(where: \.isVideo) ? .video : nil,
        ]
        let entry = SearchEntry(
            fields: fields, traits: Set(traits.compactMap(\.self)),
            date: MemoryTimeline.pickerDate(forLocalDate: memory.memoryDate) ?? memory.createdAt
        )
        return Item(entry: entry) { words in
            // The line under the title is the note, place or picture that matched, else the first note.
            let detail = (notes + [place].compactMap(\.self) + pictures).first { SearchText.has(words, in: $0) }
                ?? notes.first
            return SearchResult(
                kind: .memory,
                key: memory.memoryID,
                title: memory.title,
                detail: detail.map { SearchText.snippet(of: $0, words: words) },
                label: memory.place?.shortName,
                date: day ?? memory.createdAt,
                dateIsCalendarDay: day != nil,
                media: memory.firstPhotoAssetID.map(MediaReference.photo),
                mediaContext: memory.firstPhoto?.mediaContext ?? .init(.memory),
                destination: .memory(memory.memoryID),
                words: words
            )
        }
    }

    /// In both languages, because a person may think of a country in either.
    private static func countryNames(of place: MemoryPlace?) -> [String] {
        guard let code = place?.countryCode else { return [] }
        return ["en", "nb"].compactMap { Locale(identifier: $0).localizedString(forRegionCode: code) }
    }

    private static func stories(_ content: SearchLocalContent) -> [Item] {
        content.stories.filter { $0.unreadable != true }.map { story in
            let caption = story.caption?.trimmedNonEmpty
            let picture = story.accessibilityText?.trimmedNonEmpty
            let entry = SearchEntry(
                fields: [caption, picture].compactMap(\.self).map { SearchEntry.Field($0) },
                traits: [.story, story.isVideo ? .video : .photo],
                author: content.people.author(story.authorUserID), date: story.createdAt
            )
            return Item(entry: entry) { words in
                let fallback = String(localized: story.isVideo ? .mediaVideoLabel : .dailyChatPhotoPreview)
                let showsPicture = caption.map { !SearchText.has(words, in: $0) } ?? true
                return SearchResult(
                    kind: .story,
                    key: story.id,
                    title: SearchText.snippet(of: caption ?? picture ?? fallback, words: words),
                    detail: caption != nil && showsPicture && picture.map { SearchText.has(words, in: $0) } == true
                        ? picture.map { SearchText.snippet(of: $0, words: words) } : nil,
                    authorUserID: story.authorUserID,
                    date: story.createdAt,
                    media: story.media, mediaContext: story.mediaContext,
                    destination: .story(story.id),
                    words: words
                )
            }
        }
    }

    // MARK: - Letters and countdowns

    private static func letters(_ content: SearchLocalContent) -> [Item] {
        content.letters.compactMap { letter in
            let body = letter.unreadable == true ? nil : letter.body?.trimmedNonEmpty
            let envelope = letter.occasion?.text.trimmedNonEmpty
            guard let shown = body ?? envelope else { return nil }
            let date = letter.deliveredAt ?? letter.createdAt
            var traits: Set<SearchHints.Trait> = [.letter]
            if body != nil, letter.mediaAssetID != nil { traits.insert(.photo) }
            let entry = SearchEntry(
                fields: [body, envelope].compactMap(\.self).map { SearchEntry.Field($0) },
                traits: traits, author: content.people.author(letter.authorUserID), date: date
            )
            return Item(entry: entry) { words in
                SearchResult(
                    kind: .letter,
                    key: letter.id,
                    title: SearchText.snippet(of: shown, words: words),
                    detail: body == nil ? nil : envelope,
                    authorUserID: letter.authorUserID,
                    date: date,
                    destination: .letter(letter.id),
                    words: words
                )
            }
        }
    }

    private static func countdowns(_ content: SearchLocalContent, now: Date) -> [Item] {
        let today = LockScreenCalendarDate(containing: now, in: .current)
        return content.countdowns.filter { $0.unreadable != true && !$0.title.isEmpty }.compactMap { countdown in
            guard let original = LockScreenCalendarDate(countdown.targetDate) else { return nil }
            let shown = countdown.repeats
                .map { original.nextOccurrence(repeating: $0, onOrAfter: today).date } ?? original
            let entry = SearchEntry(
                fields: [.init(countdown.title)], traits: [.date], date: shown.startOfDay(in: .current)
            )
            return Item(entry: entry) { words in
                SearchResult(
                    kind: .date,
                    key: countdown.id,
                    title: countdown.title,
                    date: shown.startOfDay(in: .gmt),
                    dateIsCalendarDay: true,
                    destination: .dates,
                    words: words
                )
            }
        }
    }
}

nonisolated extension SearchMeanings {
    /// The table that ships with the app. Without it Search still finds words by spelling.
    static let bundled = Bundle.main.url(forResource: "SearchWords", withExtension: "bin")
        .flatMap { SearchMeanings(url: $0) }
}

private nonisolated extension Calendar {
    /// The rows show a calendar day as midnight UTC (`dateIsCalendarDay`).
    static let gmt: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
}
