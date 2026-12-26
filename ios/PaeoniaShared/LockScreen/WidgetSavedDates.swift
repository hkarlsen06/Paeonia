import Foundation

/// The couple's dates in a file of their own. They stay right for much longer than a battery level, so
/// the widgets may show them for two weeks without a visit to the app. The app removes the details file
/// when it can't rewrite it, such as while the phone is locked, and the dates stay here.
nonisolated struct WidgetSavedDates: Codable, Equatable, Sendable {
    static let path = "Widget/dates"
    /// The widget can't learn that a partner deleted a date, so every extra day is a day it can be wrong.
    static let lifetime: TimeInterval = 14 * 86_400
    /// It can't learn that a partner added one either, so "there are none" is soon out of date.
    static let noneLifetime: TimeInterval = 86_400

    let ownerID: UUID
    let coupleID: UUID
    /// When the app saved lists it had read. Nothing else may move it.
    let savedAt: Date
    let startedOn: LockScreenCalendarDate?
    let dates: LockScreenSnapshot.Dates
    /// See `WidgetPrivateDetails.hasUnopenedDates`.
    let hasUnopenedDates: Bool

    static func load(in container: URL) -> Self? {
        guard let data = try? WidgetProjection.read(container.appending(path: path), in: container) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func add(to snapshot: inout LockScreenSnapshot, owner: UUID, now: Date) {
        let age = now.timeIntervalSince(savedAt)
        guard ownerID == owner, coupleID == snapshot.coupleID, (0..<Self.lifetime).contains(age) else { return }
        snapshot.startedOn = startedOn
        snapshot.dates = dates
        snapshot.knowsDates = age < Self.noneLifetime && !hasUnopenedDates
        snapshot.knowsDatesUntil = savedAt.addingTimeInterval(Self.noneLifetime)
        snapshot.datesExpireAt = savedAt.addingTimeInterval(Self.lifetime)
    }
}

nonisolated extension LockScreenCache {
    /// The server's progress with what the app saved for this person and couple, each part only for as
    /// long as it may show.
    func merging(
        _ details: WidgetPrivateDetails?, _ saved: WidgetSavedDates?, owner: UUID, now: Date
    ) -> LockScreenCache {
        var result = details?.merged(into: self, owner: owner, now: now) ?? forExtension
        saved?.add(to: &result.snapshot, owner: owner, now: now)
        return result
    }

    /// Nobody is signed in or there is no active couple, so nothing about the two may stay.
    static func removeFiles(in container: URL) {
        for path in [relativePath, WidgetPrivateDetails.path, WidgetSavedDates.path, SavedPartnerWeather.path] {
            try? FileManager.default.removeItem(at: container.appending(path: path))
        }
    }
}
