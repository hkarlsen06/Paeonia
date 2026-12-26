import Foundation

/// What a city is called in the app's other language, so "Copenhagen" finds a place saved as "København".
/// The phone that saved it named it in its own language, and the word table knows only some cities.
nonisolated enum SearchCityNames {
    /// The ones people travel to that iOS has no names for below.
    private static let listed: [(countryCode: String, names: [String])] = [
        ("SE", ["Göteborg", "Gothenburg"]), ("DE", ["München", "Munich"]), ("DE", ["Köln", "Cologne"]),
        ("IT", ["Venezia", "Venice"]), ("IT", ["Firenze", "Florence"]), ("IT", ["Napoli", "Naples"]),
        ("NL", ["Haag", "Den Haag", "The Hague"]),
    ]

    /// The cities iOS names its time zones after, in English and Norwegian.
    private static let timeZoneCities: [SearchWord: [String]] = {
        let formatters = ["en", "nb"].map { language in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: language)
            // Only the city of the time zone.
            formatter.dateFormat = "VVV"
            return formatter
        }
        var cities: [SearchWord: [String]] = [:]
        for zone in TimeZone.knownTimeZoneIdentifiers.compactMap(TimeZone.init(identifier:)) {
            let names = formatters.map { formatter in
                formatter.timeZone = zone
                return formatter.string(from: .now)
            }
            for name in names { cities[SearchWord(name)] = names }
        }
        return cities
    }()

    /// The other names of `city`. The country tells Naples in Florida from Napoli. Moscow, Athens and most
    /// other cities that share their name with one in the time zones are in the USA.
    static func others(of city: String, countryCode: String?) -> [String] {
        // Apple Maps calls the middle of Prague "Prague 1".
        let word = SearchWord(city.replacing(/\s\d+$/, with: ""))
        let own = listed.first { $0.countryCode == countryCode && $0.names.map(SearchWord.init).contains(word) }
        let names = own?.names ?? (countryCode == "US" ? nil : timeZoneCities[word]) ?? []
        return names.filter { SearchWord($0) != word }
    }
}
