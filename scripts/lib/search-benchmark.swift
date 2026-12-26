// Run it with scripts/search-benchmark.
import Foundation

struct Corpus: Decodable {
    struct Person: Decodable { let name: String }
    let me, partner: Person
    let items: [Item]
}

struct Item: Decodable {
    struct Place: Decodable { let name: String, city: String? }
    enum Descriptions: Decodable {
        case all([String])

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            self = .all(try (try? container.decode([String].self)) ?? [container.decode(String.self)])
        }
    }

    let id, kind, at: String
    let chat, author, text, media, title, ownNote, partnerNote, textEN, textNB, topic, question, caption: String?
    let alt: Descriptions?
    let place: Place?
    let lines: [String]?
}

struct Search: Decodable {
    let q, type: String
    /// Every item that would satisfy the person, best first. Empty when nobody wrote such a thing.
    let relevant: [String]
}

/// The couple's index, with the same fields and weights as the app's `SearchLibrary`.
struct Library {
    private let index: SearchIndex
    private let ids: [String]
    private let reader: SearchHintReader

    init(_ corpus: Corpus, isNorwegian: Bool, meanings: SearchMeanings?) {
        let byID = Dictionary(uniqueKeysWithValues: corpus.items.map { ($0.id, $0) })
        let items = corpus.items.sorted { ($0.chat ?? "", $0.at) < ($1.chat ?? "", $1.at) }
        let chats = Dictionary(uniqueKeysWithValues: Set(items.compactMap(\.chat)).enumerated().map { ($1, $0) })
        ids = items.map(\.id)
        index = SearchIndex(items.map { item in
            SearchEntry(
                fields: Self.fields(of: item, byID, isNorwegian: isNorwegian), traits: Self.traits(of: item),
                author: item.author.map { $0 == "me" ? .me : .partner }, date: Self.date(item.at),
                conversation: item.chat.flatMap { chats[$0] }
            )
        }, meanings: meanings)
        reader = SearchHintReader(
            people: SearchPeople(me: [corpus.me.name], partner: [corpus.partner.name]),
            now: Self.date("2026-12-26T12:00:00") ?? .now, calendar: Self.calendar
        )
    }

    func search(_ text: String) -> [String] {
        index.search(text, hints: reader, isTyping: false).map { ids[$0.entry] }
    }

    private static func fields(of item: Item, _ byID: [String: Item], isNorwegian: Bool) -> [SearchEntry.Field] {
        var fields: [SearchEntry.Field] = []
        func add(_ text: String?, _ weight: Float = 1) {
            if let text, !text.isEmpty { fields.append(.init(text, weight: weight)) }
        }
        func addQuestion(_ question: Item, _ weight: Float, other: Float) {
            add(isNorwegian ? question.textNB : question.textEN, weight)
            add(isNorwegian ? question.textEN : question.textNB, other)
        }
        for text in [item.text, item.title, item.ownNote, item.partnerNote, item.caption] { add(text) }
        add(item.place?.name)
        add(item.place?.city)
        item.lines?.forEach { add($0) }
        if case let .all(descriptions) = item.alt { descriptions.forEach { add($0) } }
        addQuestion(item, 1, other: 0.9)
        add(item.topic, 0.5)
        if let about = item.chat?.split(separator: ":").last.flatMap({ byID[String($0)] }) {
            addQuestion(about, 0.4, other: 0)
            add(about.title, 0.4)
            add(about.caption, 0.4)
        }
        if let question = item.question.flatMap({ byID[$0] }) { addQuestion(question, 0.45, other: 0.4) }
        return fields.filter { $0.weight > 0 }
    }

    private static func traits(of item: Item) -> Set<SearchHints.Trait> {
        switch item.kind {
        case "message":
            let media: [String: SearchHints.Trait] = ["photo": .photo, "video": .video, "voice": .voice]
            return Set([.message, item.media.flatMap { media[$0] }].compactMap(\.self))
        case "memory": return [.memory, .photo]
        case "question": return [.question]
        case "answer": return [.answer]
        case "story": return [.story, .photo]
        case "letter": return [.letter]
        case "date": return [.date]
        default: return [.storyChain, .story]
        }
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo") ?? .gmt
        return calendar
    }()

    private static func date(_ text: String) -> Date? {
        let parts = text.split { !$0.isNumber }.compactMap { Int($0) }
        guard parts.count >= 3 else { return nil }
        return calendar.date(from: DateComponents(
            year: parts[0], month: parts[1], day: parts[2], hour: parts.count > 3 ? parts[3] : 12,
            minute: parts.count > 4 ? parts[4] : 0, second: parts.count > 5 ? parts[5] : 0
        ))
    }
}

struct Tally {
    private var ranks: [Int?] = []

    mutating func add(_ rank: Int?) { ranks.append(rank) }

    var line: String {
        func share(_ limit: Int) -> Double { 100 * Double(ranks.count { ($0 ?? .max) <= limit }) / Double(ranks.count) }
        let mrr = ranks.reduce(0) { $0 + ($1.map { 1 / Double($0) } ?? 0) } / Double(ranks.count)
        return String(
            format: "MRR %.3f  first %3.0f%%  top 3 %3.0f%%  top 10 %3.0f%%  found %3.0f%%  of %d",
            mrr, share(1), share(3), share(10), share(.max - 1), ranks.count
        )
    }
}

@main
struct Benchmark {
    static let types = ["exact", "typo", "form", "partial", "gist", "crosslang", "context", "sentence"]

    static func main() throws {
        let arguments = CommandLine.arguments
        let folder = URL(filePath: arguments[1]), mode = arguments[3]
        guard let meanings = SearchMeanings(url: URL(filePath: arguments[2])) else { fatalError("no word table") }
        func read<Value: Decodable>(_ name: String) throws -> Value {
            try JSONDecoder().decode(Value.self, from: Data(contentsOf: folder.appending(path: name)))
        }
        // Couple a writes English and couple b Norwegian.
        let split = mode == "--heldout" ? "heldout" : "dev"
        let couples: [(corpus: Corpus, searches: [Search], isNorwegian: Bool)] = try ["a", "b"].map {
            (try read("\($0)-corpus.json"), try read("\($0)-queries-\(split).json"), $0 == "b")
        }
        if mode == "--speed" {
            speed(couples.flatMap(\.corpus.items).compactMap(\.text), couples.flatMap(\.searches).map(\.q), meanings)
            return
        }
        for table in [meanings, nil] {
            var all = Tally(), byType: [String: Tally] = [:], shownForNothing: [Int] = []
            for couple in couples {
                let library = Library(couple.corpus, isNorwegian: couple.isNorwegian, meanings: table)
                for search in couple.searches {
                    let found = library.search(search.q)
                    guard !search.relevant.isEmpty else {
                        shownForNothing.append(found.count)
                        continue
                    }
                    let rank = found.firstIndex { search.relevant.contains($0) }.map { $0 + 1 }
                    all.add(rank)
                    byType[search.type, default: Tally()].add(rank)
                    if mode == "--misses", table != nil, (rank ?? .max) > 3 {
                        print("  \(search.type): \(search.q), wanted \(search.relevant.prefix(3)), got \(found.prefix(3))")
                    }
                }
            }
            print(table == nil ? "\nwithout the word table" : "\nas the app searches")
            print("  all        \(all.line)")
            for type in types {
                print("  \(type.padding(toLength: 10, withPad: " ", startingAt: 0)) \(byType[type]?.line ?? "")")
            }
            print("  results shown when nothing fits: \(shownForNothing)")
        }
    }

    private static func speed(_ texts: [String], _ searches: [String], _ meanings: SearchMeanings) {
        let clock = ContinuousClock()
        let reader = SearchHintReader(people: SearchPeople(me: [], partner: []), now: .now, calendar: .current)
        for size in [1_000, 5_000, 20_000] {
            let entries = (0..<size).map { number in
                let words = (texts[number % texts.count] + " " + (texts.randomElement() ?? "")).split(separator: " ")
                return SearchEntry(
                    fields: [.init(words.shuffled().prefix(9).joined(separator: " "))], traits: [.message],
                    date: Date(timeIntervalSince1970: 1_700_000_000 + Double(number) * 600), conversation: 1
                )
            }
            var index = SearchIndex([], meanings: nil)
            let built = clock.measure { index = SearchIndex(entries, meanings: meanings) }
            let times = searches.map { search in clock.measure { _ = index.search(search, hints: reader) } }.sorted()
            func text(_ time: Duration) -> String {
                time.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1)))
            }
            print("\(size) entries: indexed in \(text(built)), median search \(text(times[times.count / 2])), "
                + "slowest \(text(times[times.count - 1]))")
        }
    }
}
