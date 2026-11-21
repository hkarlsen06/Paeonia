import CoreLocation

/// The coordinates shared by the map camera and its avatars. Small GPS changes keep
/// the displayed place. Your own place follows each move of the live feed, and the
/// partner's place waits until they move 250 m from it.
nonisolated struct HomeMapLocations {
    let current: CLLocationCoordinate2D
    let partner: CLLocationCoordinate2D

    func retainingNearbyLocations(from latest: Self) -> Self {
        Self(
            current: retained(current, latest.current, within: LocationUpdatePlan.liveFeedDistanceMeters),
            partner: retained(partner, latest.partner, within: RoutineLocationThrottle.minimumDistanceMeters)
        )
    }

    private func retained(
        _ displayed: CLLocationCoordinate2D,
        _ latest: CLLocationCoordinate2D,
        within meters: CLLocationDistance
    ) -> CLLocationCoordinate2D {
        let distance = CLLocation(latitude: displayed.latitude, longitude: displayed.longitude)
            .distance(from: CLLocation(latitude: latest.latitude, longitude: latest.longitude))
        return distance < meters ? displayed : latest
    }
}
