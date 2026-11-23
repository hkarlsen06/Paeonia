import Foundation

/// The words for the partner's weather and battery, shared by the badge and the sheet.
enum PartnerStatusText {
    /// "Busy until 15:00, Snow, −3°, Battery 64 %, charging", for VoiceOver, with only the values
    /// the badge shows.
    static func spoken(_ summary: PartnerStatusSummary) -> String {
        var parts: [String] = []
        if summary.isBusy {
            parts.append(busy(until: summary.busyUntil))
        }
        if case let .current(temperature, _, condition) = summary.weather {
            parts.append(weather(temperatureC: temperature, condition: condition))
        }
        if case let .level(percent, isCharging) = summary.battery {
            parts.append(battery(percent: percent, isCharging: isCharging))
        }
        return parts.formatted(.list(type: .and, width: .narrow))
    }

    /// "Busy until 15:00", or "Busy" until they turn it off.
    static func busy(until: Date?) -> String {
        guard let until else { return String(localized: .homePartnerStatusBusy) }
        return String(localized: .homePartnerStatusBusyUntil(until.formatted(date: .omitted, time: .shortened)))
    }

    /// "You show as busy until 15:00", or until you turn it off, over the menu that ends it.
    static func ownBusy(until: Date?) -> String {
        guard let until else { return String(localized: .homeOwnStatusBusy) }
        return String(localized: .homeOwnStatusBusyUntil(until.formatted(date: .omitted, time: .shortened)))
    }

    /// "Battery 64 %", or "Battery 64 %, charging".
    static func battery(percent: Int, isCharging: Bool) -> String {
        let level = LockScreenBattery.percentText(percent, locale: .current)
        return isCharging
            ? String(localized: .homePartnerStatusBatteryCharging(level))
            : String(localized: .homePartnerStatusBatteryLevel(level))
    }

    /// "Snow, −3°", or only the temperature for a condition WeatherKit no longer names.
    static func weather(temperatureC: Double, condition: String) -> String {
        let temperature = LockScreenWeather.temperatureText(celsius: temperatureC, locale: .current)
        guard let name = PartnerWeatherCondition.name(condition) else { return temperature }
        return [name, temperature].formatted(.list(type: .and, width: .narrow))
    }
}
