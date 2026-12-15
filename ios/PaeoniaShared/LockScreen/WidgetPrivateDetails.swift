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
        safe.snapshot.startedOn = startedOn
        safe.snapshot.dates = dates
        safe.snapshot.battery = battery
        if let time = locationUpdatedAt, (0..<3_600).contains(now.timeIntervalSince(time)) {
            safe.snapshot.locationExpiresAt = time.addingTimeInterval(3_600)
            safe.snapshot.distance = distance
            safe.snapshot.weather = weather
            safe.snapshot.partner = .init(name: nil, usesNickname: false, timeZoneID: timeZoneID)
        }
        return safe
    }
}

nonisolated extension LockScreenSnapshot {
    /// WidgetKit can render a previously constructed timeline without running the extension again.
    func redactingExpiredDetails(at now: Date) -> Self {
        if let deadline = privateDetailsExpireAt, now >= deadline {
            return LockScreenCache(fetchedAt: now, snapshot: self).forExtension.snapshot
        }
        guard let deadline = locationExpiresAt, now >= deadline else { return self }
        var snapshot = self
        snapshot.partner = nil
        snapshot.distance = nil
        snapshot.weather = nil
        snapshot.locationExpiresAt = nil
        return snapshot
    }
}
