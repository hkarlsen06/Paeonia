import CoreLocation
import WeatherKit

/// Asks WeatherKit for the current weather at a position and keeps only what the partner sees:
/// the temperature, the condition and its symbol. The position never leaves this file, and nothing
/// here logs it.
enum OwnWeatherLookup {
    static func current(at location: CLLocation) async throws -> OwnWeatherReport {
        let weather = try await WeatherService.shared.weather(for: location, including: .current)
        return OwnWeatherReport(
            temperatureC: weather.temperature.converted(to: .celsius).value,
            condition: weather.condition.rawValue,
            symbolName: weather.symbolName,
            isDaylight: weather.isDaylight,
            asOf: weather.date
        )
    }
}
