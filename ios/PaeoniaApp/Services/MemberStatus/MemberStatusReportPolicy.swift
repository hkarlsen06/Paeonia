import CoreLocation

/// When this phone sends its battery and looks up its weather again. Each report can push the
/// partner's widgets, and each lookup costs a WeatherKit call, so small changes wait.
nonisolated enum MemberStatusReportPolicy {
    struct SentBattery: Equatable, Sendable {
        let level: Int
        let isCharging: Bool
        let at: Date
    }

    struct WeatherLookup: Equatable, Sendable {
        let latitude: Double
        let longitude: Double
        let at: Date
    }

    /// A report or lookup this old is sent again even when nothing moved.
    static let refreshInterval: TimeInterval = 30 * 60
    static let batteryStep = 5
    static let weatherDistanceMeters: CLLocationDistance = 3_000

    /// Nothing sent this launch, charging started or stopped, the level moved 5 points, or half an hour passed.
    static func sendsBattery(_ report: OwnBatteryReport, after last: SentBattery?) -> Bool {
        guard let last else { return true }
        return last.isCharging != report.isCharging
            || abs(last.level - report.level) >= batteryStep
            || report.readAt.timeIntervalSince(last.at) >= refreshInterval
    }

    /// Nothing looked up this launch, half an hour passed, or the phone moved 3 km.
    static func looksUpWeather(at location: CLLocation, now: Date, after last: WeatherLookup?) -> Bool {
        guard let last else { return true }
        let moved = location.distance(from: CLLocation(latitude: last.latitude, longitude: last.longitude))
        return now.timeIntervalSince(last.at) >= refreshInterval || moved >= weatherDistanceMeters
    }
}
