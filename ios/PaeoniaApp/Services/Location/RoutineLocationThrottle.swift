import CoreLocation
import Foundation

/// Paces *routine* location updates: how often the open app looks up the
/// phone's place, and whether a place it found is worth writing to the backend.
///
/// Without the check, every scene activation queued an
/// `update_latest_partner_location` write — which then kicked off a full
/// local-change sync — even when the user hadn't moved. Only routine updates
/// are throttled: a manual pull-to-refresh or a settings toggle always writes,
/// because the user explicitly asked for a fresh position.
nonisolated enum RoutineLocationThrottle {
    /// While the app is open, `LocationUpdateController` asks for one position this often.
    static let openCheckInterval: TimeInterval = 60
    /// Send a routine update only once the new fix is at least this much newer than the
    /// last sent one… It sits below `openCheckInterval`, so each minute's position is sent
    /// even when it comes back a few seconds sooner after its check than the last one did.
    /// Comparing fix times, not the clock, keeps a cached fix that iOS hands back again
    /// from being sent again.
    static let minimumInterval: TimeInterval = 45
    /// …unless the device has moved at least this far since that fix, as when the app
    /// opens again a little way down the road.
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
