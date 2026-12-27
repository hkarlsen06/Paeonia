import Foundation

/// The partner's battery, as the Us tab and the "Their battery" widgets show it.
nonisolated enum LockScreenBattery: Equatable, Sendable {
    /// The partner keeps their battery to themselves, or their phone has not sent one yet.
    case notShared
    /// The last reading is more than `maxAge` old, so it says nothing about now.
    case tooOld
    case level(percent: Int, isCharging: Bool)

    /// A phone that has not reported for this long is probably off or out of Paeonia's reach.
    static let maxAge: TimeInterval = 12 * 60 * 60

    init(_ battery: LockScreenSnapshot.Battery?, now: Date) {
        guard let battery else {
            self = .notShared
            return
        }
        guard now.timeIntervalSince(battery.reportedAt) <= Self.maxAge else {
            self = .tooOld
            return
        }
        self = .level(percent: min(max(battery.level, 0), 100), isCharging: battery.charging)
    }

    /// When a shown reading becomes too old, so a widget timeline can change then without a fetch.
    static func expiry(of battery: LockScreenSnapshot.Battery?) -> Date? {
        // Exactly maxAge is still current. The next entry after this can be hours away.
        battery.map { $0.reportedAt.addingTimeInterval(maxAge + 1) }
    }

    /// "80 %" or "80%", in `locale`'s style.
    static func percentText(_ percent: Int, locale: Locale) -> String {
        (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }

    /// The SF Symbol for a level: a bolt while charging, otherwise the battery filled to the nearest quarter.
    static func symbolName(percent: Int, isCharging: Bool) -> String {
        if isCharging { return "battery.100percent.bolt" }
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}
