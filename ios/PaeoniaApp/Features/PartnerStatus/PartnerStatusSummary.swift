import Foundation

/// What the Us tab shows of the partner at one moment, from the last reading. Each value goes once it
/// is too old (`LockScreenBattery.maxAge`, `LockScreenWeather.maxAge`).
nonisolated struct PartnerStatusSummary: Equatable, Sendable {
    let battery: LockScreenBattery
    let weather: LockScreenWeather
    let clock: LockScreenPartnerClock?

    init(_ reading: PartnerStatusReading?, now: Date) {
        battery = LockScreenBattery(reading?.battery, now: now)
        weather = LockScreenWeather(reading?.weather, now: now)
        clock = LockScreenPartnerClock(timeZoneID: reading?.partnerTimeZoneID)
    }

    /// The badge by the partner's avatar shows only while there is a value to show.
    var hasBadge: Bool {
        if case .level = battery { return true }
        if case .current = weather { return true }
        return false
    }
}
