import CoreLocation
import Foundation

/// Decides whether a *routine* location update (the app coming to the
/// foreground) is worth writing to the backend.
///
/// Without this, every scene activation queued an
/// `update_latest_partner_location` write — which then kicked off a full
/// local-change sync — even when the user hadn't moved. Only foreground-open
/// refreshes are throttled: a manual pull-to-refresh or a settings toggle
/// always writes, because the user explicitly asked for a fresh position.
nonisolated enum RoutineLocationThrottle {
    /// Send a routine update only once the new fix is at least this much newer than the
    /// last sent one… While the app is open, `LocationUpdateController.onStillOpen` asks
    /// for a fix more often than this, so the place your partner sees stays about a
    /// minute old even when you stand still. Comparing fix times, not the clock, keeps a
    /// cached fix that iOS hands back again from being sent again.
    static let minimumInterval: TimeInterval = 60
    /// …unless the device has moved at least this far since that fix. The live feed reports
    /// moves of this size too, so while the app is open every move it reports is sent, and
    /// both avatars move in small steps.
    static let minimumDistanceMeters: CLLocationDistance = 25

    static func shouldSend(
        lastSent: LocationPoint?,
        current: LocationPoint,
        minimumInterval: TimeInterval = minimumInterval,
        minimumDistanceMeters: CLLocationDistance = minimumDistanceMeters
    ) -> Bool {
        guard let lastSent else {
            return true
        }
        if current.capturedAt.timeIntervalSince(lastSent.capturedAt) >= minimumInterval {
            return true
        }
        return distanceMeters(from: lastSent, to: current) >= minimumDistanceMeters
    }

    static func distanceMeters(from: LocationPoint, to: LocationPoint) -> CLLocationDistance {
        let start = CLLocation(latitude: from.latitude, longitude: from.longitude)
        let end = CLLocation(latitude: to.latitude, longitude: to.longitude)
        return end.distance(from: start)
    }
}
