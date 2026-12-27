import Foundation

/// Reads when something was from a search: "july", "last summer", "i fjor", "around christmas",
/// "3 october", "mai 2025", "two weeks ago".
extension SearchHintReader {
    private static let months: [String: Int] = {
        let names = [
            "january januar jan", "february februar feb", "march mars", "april apr", "may mai", "june juni jun",
            "july juli jul", "august aug", "september sept sep", "october oktober oct okt", "november nov",
            "december desember dec des",
        ]
        return Dictionary(uniqueKeysWithValues: names.enumerated().flatMap { month, words in
            words.split(separator: " ").map { (String($0), month + 1) }
        })
    }()

    /// Words that are a month only next to a year, a day or a word such as "in", because they mean
    /// something else too. "Jul" is Christmas in Norwegian.
    private static let doubtfulMonths: Set<String> = ["may", "mars", "jul", "jan", "des", "sep", "march"]

    private enum Season: Int { case winter = 12, spring = 3, summer = 6, autumn = 9 }
    private static let seasons: [String: Season] = [
        "winter": .winter, "vinter": .winter, "vinteren": .winter, "vinteres": .winter,
        "spring": .spring, "våren": .spring, "vår": .spring,
        "summer": .summer, "sommer": .summer, "sommeren": .summer,
        "autumn": .autumn, "fall": .autumn, "høst": .autumn, "høsten": .autumn, "host": .autumn, "hosten": .autumn,
    ]
    /// Seasons whose word means something else on its own, so they need "last", "i", "in" or a year.
    private static let doubtfulSeasons: Set<String> = ["spring", "vår", "fall", "host"]

    private static let holidays: [String: (Date.Holiday)] = [
        "christmas": .christmas, "xmas": .christmas, "jul": .christmas, "jula": .christmas, "julen": .christmas,
        "julaften": .christmas, "juleaften": .christmas, "romjulen": .christmas, "romjula": .christmas,
        "easter": .easter, "paske": .easter, "pasken": .easter, "paska": .easter,
        "nyttar": .newYear, "nyttarsaften": .newYear, "halloween": .halloween,
        "valentine": .valentines, "valentines": .valentines, "valentinsdagen": .valentines, "valentinsdag": .valentines,
    ]

    private static let numbers: [String: Int] = [
        "a": 1, "one": 1, "en": 1, "ett": 1, "et": 1, "two": 2, "to": 2, "three": 3, "tre": 3, "four": 4, "fire": 4,
        "five": 5, "fem": 5, "six": 6, "seks": 6,
    ]

    func times(_ words: [String], typed: [String]) -> [SearchHints.Hint] {
        var hints: [SearchHints.Hint] = []
        var index = 0
        while index < words.count {
            if let hint = time(at: index, words, typed: typed) {
                hints.append(hint)
                index = hint.words.upperBound
            } else {
                index += 1
            }
        }
        return hints
    }

    /// Words that belong to the time after them.
    private static let leads: Set<String> = [
        "last", "this", "in", "around", "about", "during", "early", "late", "i", "om", "rundt", "sist", "forrige",
        "til",
    ]

    /// Where a time may begin: `start` is its first word, and `first` the first one after "last", "in" and the like.
    private struct Place {
        let words: [String]
        let typed: [String]
        let start: Int
        let first: Int

        var word: String { words[first] }
        var lead: String? { first > start ? words[first - 1] : nil }

        func word(after index: Int) -> String? { index + 1 < words.count ? words[index + 1] : nil }

        func hint(_ ranges: [Range<Date>], end: Int, onlyHint: Bool) -> SearchHints.Hint? {
            guard !ranges.isEmpty else { return nil }
            return SearchHints.Hint(words: start..<end, meaning: .time(ranges), isOnlyHint: onlyHint, named: first)
        }
    }

    private func time(at start: Int, _ words: [String], typed: [String]) -> SearchHints.Hint? {
        if let relative = relativeTime(at: start, words) { return relative }
        var first = start
        while first < words.count, Self.leads.contains(words[first]) { first += 1 }
        guard first < words.count else { return nil }
        let place = Place(words: words, typed: typed, start: start, first: first)
        return dayTime(place) ?? monthTime(place) ?? seasonTime(place) ?? holidayTime(place) ?? yearTime(place)
    }

    /// The year that follows a word, and where the time ends.
    private func year(after index: Int, in place: Place) -> (year: Int?, end: Int) {
        let end = index + 1
        guard let next = place.word(after: index) else { return (nil, end) }
        if let year = Self.year(next) { return (year, end + 1) }
        let isLastYear = switch (next, place.word(after: end)) {
        case ("i", "fjor"), ("last", "year"): true
        default: false
        }
        return isLastYear ? (thisYear - 1, end + 2) : (nil, end)
    }

    /// "3 october", "3. oktober 2025", "October 3".
    private func dayTime(_ place: Place) -> SearchHints.Hint? {
        guard let next = place.word(after: place.first) else { return nil }
        let named: (day: Int?, month: Int?) = if let month = Self.months[place.word] {
            (Int(next), month)
        } else {
            (Int(place.word), Self.months[next])
        }
        guard let day = named.day, let month = named.month, (1...31).contains(day) else { return nil }
        let (year, end) = year(after: place.first + 1, in: place)
        return place.hint(days(day, month, year), end: end, onlyHint: true)
    }

    private func monthTime(_ place: Place) -> SearchHints.Hint? {
        guard let month = Self.months[place.word] else { return nil }
        let (year, end) = year(after: place.first, in: place)
        if place.word == "jul" {
            // Christmas in Norwegian, and July in English when a year follows it.
            guard let year else { return nil }
            return place.hint(holidays(.christmas, year) + months(month, year), end: end, onlyHint: true)
        }
        let isCertain = year != nil || place.lead != nil
        guard isCertain || !Self.doubtfulMonths.contains(place.word) else { return nil }
        return place.hint(months(month, year), end: end, onlyHint: isCertain)
    }

    private func seasonTime(_ place: Place) -> SearchHints.Hint? {
        let typed = place.typed[place.first].lowercased()
        guard let season = Self.seasons[typed] ?? Self.seasons[place.word] else { return nil }
        let (year, end) = year(after: place.first, in: place)
        // "Var" is "was", and folding makes it look like "vår".
        let isDoubtful = Self.doubtfulSeasons.contains(typed) || Self.doubtfulSeasons.contains(place.word)
        guard year != nil || place.lead != nil || !isDoubtful else { return nil }
        return place.hint(seasons(season.rawValue, year, lead: place.lead), end: end, onlyHint: false)
    }

    private func holidayTime(_ place: Place) -> SearchHints.Hint? {
        if place.word == "new", place.word(after: place.first)?.hasPrefix("year") == true {
            let (year, end) = year(after: place.first + 1, in: place)
            return place.hint(holidays(.newYear, year), end: end, onlyHint: false)
        }
        guard let holiday = Self.holidays[place.word] else { return nil }
        let (year, end) = year(after: place.first, in: place)
        return place.hint(holidays(holiday, year), end: end, onlyHint: false)
    }

    private func yearTime(_ place: Place) -> SearchHints.Hint? {
        guard let year = Self.year(place.word), let range = range(year: year, month: 1, months: 12) else { return nil }
        return place.hint([range], end: place.first + 1, onlyHint: true)
    }

    // MARK: - Relative to today

    private func relativeTime(at start: Int, _ words: [String]) -> SearchHints.Hint? {
        func says(_ phrase: String) -> Bool {
            let parts = phrase.split(separator: " ").map(String.init)
            return start + parts.count <= words.count && Array(words[start..<start + parts.count]) == parts
        }
        func hint(_ phrase: String, _ range: Range<Date>?) -> SearchHints.Hint? {
            guard let range else { return nil }
            let length = phrase.split(separator: " ").count
            return SearchHints.Hint(words: start..<start + length, meaning: .time([range]), isOnlyHint: true)
        }
        let today = calendar.startOfDay(for: now)
        func back(_ component: Calendar.Component, _ from: Int, _ until: Int) -> Range<Date>? {
            guard let first = calendar.date(byAdding: component, value: -from, to: today),
                  let last = calendar.date(byAdding: component, value: -until, to: today), first < last
            else { return nil }
            return first..<last
        }
        for phrase in ["today", "i dag", "idag"] where says(phrase) { return hint(phrase, back(.day, 0, -1)) }
        for phrase in ["yesterday", "i gar", "igar"] where says(phrase) { return hint(phrase, back(.day, 1, 0)) }
        for phrase in ["last week", "forrige uke", "sist uke"] where says(phrase) {
            return hint(phrase, back(.day, 14, 4))
        }
        for phrase in ["last month", "forrige maned", "sist maned"] where says(phrase) {
            return hint(phrase, back(.day, 62, 14))
        }
        // "I fjor sommer" is read as a season of last year.
        for phrase in ["last year", "i fjor", "ifjor"] where says(phrase) {
            let after = start + phrase.split(separator: " ").count
            if after < words.count, let season = Self.seasons[words[after]] {
                let ranges = seasons(season.rawValue, thisYear - 1, lead: nil)
                return SearchHints.Hint(words: start..<after + 1, meaning: .time(ranges), isOnlyHint: true)
            }
            return hint(phrase, range(year: thisYear - 1, month: 1, months: 12))
        }
        return timeAgo(at: start, words)
    }

    /// "Two weeks ago", "3 months ago", "for to uker siden".
    private func timeAgo(at start: Int, _ words: [String]) -> SearchHints.Hint? {
        let units: [String: Calendar.Component] = [
            "day": .day, "days": .day, "dag": .day, "dager": .day, "week": .weekOfYear, "weeks": .weekOfYear,
            "uke": .weekOfYear, "uker": .weekOfYear, "month": .month, "months": .month, "maned": .month,
            "maneder": .month, "year": .year, "years": .year, "ar": .year,
        ]
        let first = words[start] == "for" ? start + 1 : start
        guard first + 2 < words.count, let unit = units[words[first + 1]], ["ago", "siden"].contains(words[first + 2]),
              let count = Int(words[first]) ?? Self.numbers[words[first]], count > 0, count < 1_000,
              let middle = calendar.date(byAdding: unit, value: -count, to: now)
        else { return nil }
        // People are off by about a quarter of the time that has passed.
        let slack = max(86_400, now.timeIntervalSince(middle) / 4)
        let range = middle.addingTimeInterval(-slack)..<min(now, middle.addingTimeInterval(slack))
        return SearchHints.Hint(words: start..<first + 3, meaning: .time([range]), isOnlyHint: true)
    }

    // MARK: - Calendar

    private var thisYear: Int { calendar.component(.year, from: now) }

    private static func year(_ word: String) -> Int? {
        guard word.count == 4, let year = Int(word), (1_990...2_100).contains(year) else { return nil }
        return year
    }

    private func date(_ year: Int, _ month: Int, _ day: Int = 1) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    private func range(year: Int, month: Int, months count: Int) -> Range<Date>? {
        guard let start = date(year, month), let end = calendar.date(byAdding: .month, value: count, to: start) else {
            return nil
        }
        return start..<end
    }

    /// The years a search without one may mean: the latest that has begun, then the ones before it.
    private func years(_ year: Int?, startingIn month: Int) -> [Int] {
        if let year { return [year] }
        let latest = month <= calendar.component(.month, from: now) ? thisYear : thisYear - 1
        return [latest, latest - 1, latest - 2, latest - 3]
    }

    private func months(_ month: Int, _ year: Int?) -> [Range<Date>] {
        years(year, startingIn: month).compactMap { range(year: $0, month: month, months: 1) }
    }

    /// A season runs three months. "Last summer" said in autumn is the one that just ended, and said in
    /// summer the one the year before.
    private func seasons(_ month: Int, _ year: Int?, lead: String?) -> [Range<Date>] {
        let years = if let year { month == 12 ? [year - 1, year] : [year] } else { years(nil, startingIn: month) }
        var ranges = years.compactMap { range(year: $0, month: month, months: 3) }
        if year == nil, ["last", "sist", "forrige"].contains(lead), ranges.first?.contains(now) == true {
            ranges.removeFirst()
        }
        return ranges
    }

    private func days(_ day: Int, _ month: Int, _ year: Int?) -> [Range<Date>] {
        years(year, startingIn: month).compactMap { year in
            // Calendar rolls 29 February into March in a year without a leap day.
            guard let start = date(year, month, day), calendar.component(.day, from: start) == day,
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
            return start..<end
        }
    }

    private func holidays(_ holiday: Date.Holiday, _ year: Int?) -> [Range<Date>] {
        let candidates = year.map { [$0] } ?? [thisYear, thisYear - 1, thisYear - 2, thisYear - 3]
        return candidates.compactMap { year -> Range<Date>? in
            guard let day = holiday.day(in: year, calendar: calendar),
                  let start = calendar.date(byAdding: .day, value: -holiday.before, to: day),
                  let end = calendar.date(byAdding: .day, value: holiday.after + 1, to: day) else { return nil }
            return start..<end
        }.filter { year != nil || $0.lowerBound <= now }
    }
}

extension Date {
    /// A holiday people place their memories by, with the days around it that they mean.
    fileprivate enum Holiday {
        case christmas, newYear, easter, halloween, valentines

        var before: Int {
            switch self {
            case .christmas: 6
            case .newYear: 1
            case .easter: 9
            case .halloween: 4
            case .valentines: 2
            }
        }

        var after: Int {
            switch self {
            case .christmas: 7
            case .newYear: 2
            case .easter: 2
            case .halloween, .valentines: 2
            }
        }

        func day(in year: Int, calendar: Calendar) -> Date? {
            let (month, day) = switch self {
            case .christmas: (12, 24)
            // New Year's Eve of the year before, so "nyttår 2026" is the night into 2026.
            case .newYear: (1, 1)
            case .easter: Self.easterSunday(year)
            case .halloween: (10, 31)
            case .valentines: (2, 14)
            }
            return calendar.date(from: DateComponents(year: year, month: month, day: day))
        }

        /// The anonymous Gregorian computus, from the year's place in the moon's 19-year cycle and its century.
        private static func easterSunday(_ year: Int) -> (month: Int, day: Int) {
            let moon = year % 19, century = year / 100, rest = year % 100
            let correction = (century - (century + 8) / 25 + 1) / 3
            let fullMoon = (19 * moon + century - century / 4 - correction + 15) % 30
            let weekday = (32 + 2 * (century % 4) + 2 * (rest / 4) - fullMoon - rest % 4) % 7
            let late = 7 * ((moon + 11 * fullMoon + 22 * weekday) / 451)
            let dayOfYear = fullMoon + weekday - late + 114
            return (dayOfYear / 31, dayOfYear % 31 + 1)
        }
    }
}
