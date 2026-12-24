import Foundation

/// Only the app can produce these values from its authorized, local snapshots.
/// The widget merges them into an operational snapshot for the same relationship.
nonisolated struct WidgetPrivateDetails: Codable, Equatable, Sendable {
    static let path = "Widget/private-details"
    let ownerID: UUID
    let coupleID: UUID
    let epochID: UUID
    var updatedAt: Date
    var startedOn: LockScreenCalendarDate?
    var dates: LockScreenSnapshot.Dates
    var battery: LockScreenSnapshot.Battery?
    var distance: LockScreenSnapshot.Distance?
    var weather: LockScreenSnapshot.Weather?
    var timeZoneID: String?
    var locationUpdatedAt: Date?
    // 1.0.2 and older neither write nor read those below. A missing value means the widget can't tell.
    /// True when the app has read the couple's lists.
    var knowsDates: Bool?
    /// True when the couple has a countdown this phone can't open. `dates` is then missing one.
    var hasUnopenedDates: Bool?
    /// True while one of the two has location sharing switched off.
    var isLocationOff: Bool?
    /// True while iOS keeps this phone's location from Paeonia, even if the person shares it in the app.
    var needsLocationAccess: Bool?
    /// True when the server's last answer had no battery, false when it had one. A failed answer says neither.
    var isBatteryOff: Bool?

    static func load(in container: URL) -> Self? {
        let url = container.appending(path: path)
        guard let data = try? WidgetProjection.read(url, in: container) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func merged(into cache: LockScreenCache, owner: UUID, now: Date) -> LockScreenCache {
        var safe = cache.forExtension
        guard ownerID == owner, coupleID == safe.snapshot.coupleID,
              (0..<86_400).contains(now.timeIntervalSince(updatedAt)) else { return safe }
        safe.snapshot.privateDetailsExpireAt = updatedAt.addingTimeInterval(86_400)
        // 1.0.2 saves the dates only here, without a clock of their own, so these keep a day.
        safe.snapshot.datesExpireAt = updatedAt.addingTimeInterval(86_400)
        safe.snapshot.startedOn = startedOn
        safe.snapshot.dates = dates
        safe.snapshot.knowsDates = knowsDates == true && hasUnopenedDates != true
        safe.snapshot.battery = battery
        safe.snapshot.isLocationOff = isLocationOff ?? false
        safe.snapshot.needsLocationAccess = needsLocationAccess ?? false
        safe.snapshot.isBatteryOff = isBatteryOff ?? false
        if let time = locationUpdatedAt, (0..<3_600).contains(now.timeIntervalSince(time)) {
            safe.snapshot.locationExpiresAt = time.addingTimeInterval(3_600)
            safe.snapshot.distance = distance
            safe.snapshot.weather = weather
            safe.snapshot.partner = .init(timeZoneID: timeZoneID)
        }
        return safe
    }
}

/// What a widget may claim about the couple. An empty value can also mean that the details are missing
/// or too old, and then the widget says so instead of blaming the couple's settings.
nonisolated extension LockScreenSnapshot {
    /// "Not shared" only while the widget knows. Otherwise the battery is not updated.
    func batteryStatus(at now: Date) -> LockScreenBattery {
        battery == nil && !isBatteryOff ? .tooOld : LockScreenBattery(battery, now: now)
    }

    /// "Not shared" only while one of the two has their location off. Otherwise the weather is not updated.
    func weatherStatus(at now: Date) -> LockScreenWeather {
        weather == nil && !isLocationOff ? .tooOld : LockScreenWeather(weather, now: now)
    }

    /// "Turn on location" only while one of the two has it off, or iOS keeps it from Paeonia on this phone.
    /// Otherwise the distance is not updated, also during a pause, so the widget never gives a pause away.
    var distanceStatus: LockScreenDistance {
        distance == nil && !isLocationOff && !needsLocationAccess ? .tooOld : LockScreenDistance(distance)
    }
}

nonisolated extension LockScreenSnapshot {
    /// WidgetKit can render a previously constructed timeline without running the extension again.
    func redactingExpiredDetails(at now: Date) -> Self {
        func isPast(_ deadline: Date?) -> Bool { deadline.map { now >= $0 } ?? false }
        var snapshot = self
        if isPast(locationExpiresAt) || isPast(privateDetailsExpireAt) {
            snapshot.partner = nil
            snapshot.distance = nil
            snapshot.weather = nil
            snapshot.locationExpiresAt = nil
        }
        if isPast(privateDetailsExpireAt) {
            snapshot.battery = nil
            snapshot.isLocationOff = false
            snapshot.needsLocationAccess = false
            snapshot.isBatteryOff = false
            snapshot.privateDetailsExpireAt = nil
        }
        if isPast(knowsDatesUntil) || isPast(datesExpireAt) {
            snapshot.knowsDates = false
            snapshot.knowsDatesUntil = nil
        }
        if isPast(datesExpireAt) {
            snapshot.startedOn = nil
            snapshot.dates = .init(countdowns: [], birthdays: [])
            snapshot.datesExpireAt = nil
        }
        return snapshot
    }
}
