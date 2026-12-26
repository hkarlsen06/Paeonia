import Foundation

/// The partner's last weather, which only the app reads. Nobody can look it up again while the partner
/// has paused their location, so an app that lost it in a restart would show the pause.
nonisolated struct SavedPartnerWeather: Codable, Equatable, Sendable {
    static let path = "Widget/partner-weather"

    let ownerID: UUID
    let coupleID: UUID
    let weather: LockScreenSnapshot.Weather

    /// Nil for another person or couple, and once the weather is too old to show.
    static func load(in container: URL, owner: UUID, couple: UUID, now: Date) -> LockScreenSnapshot.Weather? {
        guard let data = try? WidgetProjection.read(container.appending(path: path), in: container),
              let saved = try? JSONDecoder().decode(Self.self, from: data),
              saved.ownerID == owner, saved.coupleID == couple,
              case .current = LockScreenWeather(saved.weather, now: now) else { return nil }
        return saved.weather
    }

    func store(in container: URL) throws {
        let url = container.appending(path: Self.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try WidgetProjection.write(JSONEncoder().encode(self), to: url, in: container)
    }

    /// Also works while the phone is locked, when nobody can open the file.
    static func removeOld(in container: URL, now: Date) {
        let url = container.appending(path: path)
        guard let saved = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              now.timeIntervalSince(saved) > LockScreenWeather.maxAge else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
