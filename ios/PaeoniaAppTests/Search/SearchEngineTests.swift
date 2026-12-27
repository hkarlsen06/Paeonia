import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaSearch

/// What a typed search is taken to mean, and which text comes first for it. The tests know no word
/// meanings, so only spelling, dates and names decide.
@MainActor
struct SearchEngineTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo") ?? .gmt
        return calendar
    }()

    private static func day(_ text: String) -> Date {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) ?? .distantPast
    }

    /// 10 March 2026.
    private static let reader = SearchHintReader(
        people: SearchPeople(me: ["Alex"], partner: ["Robin"]),
        now: day("2026-03-10").addingTimeInterval(43_200), calendar: calendar
    )

    private static func hints(in search: String) -> [SearchHints.Hint] {
        reader.hints(in: SearchTokenizer.tokens(in: search).map { search[$0.range].lowercased() }).hints
    }

    @Test(arguments: [
        ("beach last summer", "2025-06-01", "2025-09-01"),
        ("i fjor sommer", "2025-06-01", "2025-09-01"),
        ("last winter", "2025-12-01", "2026-03-01"),
        ("3. oktober", "2025-10-03", "2025-10-04"),
        ("dinner february 9 2024", "2024-02-09", "2024-02-10"),
        ("påsken 2024", "2024-03-22", "2024-04-03"),
        ("jul 2024", "2024-12-18", "2025-01-01"),
        ("yesterday", "2026-03-09", "2026-03-10"),
        ("two weeks ago", "2026-02-21", "2026-02-28"),
    ])
    func readsWhenItWas(search: String, first: String, end: String) throws {
        let ranges = Self.hints(in: search).compactMap { hint in
            if case let .time(ranges) = hint.meaning { ranges.first } else { nil }
        }
        let range = try #require(ranges.first)
        #expect(Self.calendar.isDate(range.lowerBound, inSameDayAs: Self.day(first)))
        #expect(Self.calendar.isDate(range.upperBound, inSameDayAs: Self.day(end)))
    }

    @Test(arguments: ["det var gøy", "may i come", "for to be"])
    func readsNoDateIntoOrdinaryWords(search: String) {
        #expect(!Self.hints(in: search).contains { if case .time = $0.meaning { true } else { false } })
    }

    @Test func leapDayWithoutAYearFindsTheLastLeapDay() {
        let dates = Self.hints(in: "29. februar").flatMap { hint -> [Date] in
            if case let .time(ranges) = hint.meaning { return ranges.map(\.lowerBound) }
            return []
        }
        #expect(dates == [Self.day("2024-02-29")])
    }

    private static func entry(_ text: String, _ date: String, _ author: SearchHints.Author) -> SearchEntry {
        SearchEntry(fields: [.init(text)], traits: [.message], author: author, date: day(date))
    }

    private static let index = SearchIndex([
        entry("We should try the restaurants by the canal", "2025-11-02", .me),
        entry("Sommerferien i Lofoten", "2024-07-04", .partner),
        entry("Kan du spørre henne om nøkkelen", "2025-10-12", .partner),
        entry("The last day at the beach", "2025-07-15", .me),
        entry("A day at the beach", "2025-12-29", .partner),
        entry("Robin knows where the tent is", "2025-08-01", .me),
    ], meanings: nil)

    @Test(arguments: [
        ("resturant", 0), ("ferie", 1), ("nokkel", 2), ("hens", nil), ("beach last summer", 3),
        ("what robin said about the beach", 4), ("robin", 5), ("canal restaurants", 0),
    ] as [(String, Int?)])
    func putsTheRightTextFirst(search: String, expected: Int?) {
        #expect(Self.index.search(search, hints: Self.reader, isTyping: false).first?.entry == expected)
    }

    @Test func yesterdayDoesNotIncludeMidnightToday() {
        let index = SearchIndex([
            SearchEntry(fields: [], traits: [.date], date: Self.day("2026-03-09")),
            SearchEntry(fields: [], traits: [.date], date: Self.day("2026-03-10")),
        ], meanings: nil)
        let hits = index.search("yesterday", hints: Self.reader)
        #expect(hits.first?.entry == 0)
        #expect(hits.filter(\.hasEveryWord).map(\.entry) == [0])
    }

    /// "Last" only says which summer.
    @Test func marksNoWordThatOnlySaysWhen() {
        let hit = Self.index.search("beach last summer", hints: Self.reader, isTyping: false).first
        #expect(hit?.words == [SearchWord("beach")])
    }
}
