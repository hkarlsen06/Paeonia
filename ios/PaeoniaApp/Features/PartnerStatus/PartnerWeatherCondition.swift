import WeatherKit

/// The name of a WeatherKit condition in the phone's language, such as "Mostly Cloudy". Nil for a
/// raw value this iOS does not know. It only reads WeatherKit's names and calls no service.
enum PartnerWeatherCondition {
    static func name(_ rawValue: String) -> String? {
        WeatherCondition(rawValue: rawValue)?.description
    }
}
