import Foundation

/// What the Us tab shows of the partner at one moment, from the last reading. Each value goes once it
/// is too old (`LockScreenBattery.maxAge`, `LockScreenWeather.maxAge`).
nonisolated struct PartnerStatusSummary: Equatable, Sendable {
    let battery: LockScreenBattery
    let weather: LockScreenWeather
    let clock: LockScreenPartnerClock?
    /// The partner shows as busy (`TalkStatus`).
    let isBusy: Bool
    /// When the partner's busy time ends, nil while busy until they turn it off.
    let busyUntil: Date?

    init(_ reading: PartnerStatusReading?, now: Date) {
        battery = LockScreenBattery(reading?.battery, now: now)
        // While both share, missing weather is only old. "Not shared" would be wrong, and show a pause.
        let lacksWeather = reading?.weather == nil && reading?.weatherFixID != nil
        weather = lacksWeather ? .tooOld : LockScreenWeather(reading?.weather, now: now)
        clock = LockScreenPartnerClock(timeZoneID: reading?.partnerTimeZoneID)
        isBusy = reading?.partnerTalkStatus?.isBusy(at: now) == true
        busyUntil = isBusy ? reading?.partnerTalkStatus?.busyUntil : nil
    }

    /// The badge by the partner's avatar shows only while there is a value to show.
    var hasBadge: Bool {
        if isBusy { return true }
        if case .level = battery { return true }
        if case .current = weather { return true }
        return false
    }
}
