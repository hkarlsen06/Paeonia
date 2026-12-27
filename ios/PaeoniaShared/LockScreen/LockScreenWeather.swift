import Foundation

/// The weather where the partner is, as the Us tab and the "Their weather" widgets show it. It comes
/// only while both partners share their location.
nonisolated enum LockScreenWeather: Equatable, Sendable {
    /// Either partner has location sharing off, this person paused it, or the partner's phone has not sent any yet.
    case notShared
    /// The last weather is more than `maxAge` old, so it says nothing about now.
    case tooOld
    case current(temperatureC: Double, symbolName: String, condition: String)

    static let maxAge: TimeInterval = 3 * 60 * 60

    init(_ weather: LockScreenSnapshot.Weather?, now: Date) {
        guard let weather else {
            self = .notShared
            return
        }
        guard now.timeIntervalSince(weather.reportedAt) <= Self.maxAge else {
            self = .tooOld
            return
        }
        self = .current(temperatureC: weather.temperatureC, symbolName: weather.symbol, condition: weather.condition)
    }

    /// When shown weather becomes too old, so a widget timeline can change then without a fetch.
    static func expiry(of weather: LockScreenSnapshot.Weather?) -> Date? {
        // Exactly maxAge is still current. The next entry after this can be hours away.
        weather.map { $0.reportedAt.addingTimeInterval(maxAge + 1) }
    }

    /// "12°" in Celsius, or in Fahrenheit for a US locale, as a whole number.
    static func temperatureText(celsius: Double, locale: Locale) -> String {
        let unit: UnitTemperature = locale.measurementSystem == .us ? .fahrenheit : .celsius
        var value = Measurement(value: celsius, unit: UnitTemperature.celsius).converted(to: unit).value.rounded()
        // -0.3 rounds to -0, which would read "-0°".
        if value == 0 { value = 0 }
        return Measurement(value: value, unit: unit).formatted(
            .measurement(
                width: .narrow, usage: .asProvided, hidesScaleName: true,
                numberFormatStyle: .number.precision(.fractionLength(0))
            )
            .locale(locale)
        )
    }
}
