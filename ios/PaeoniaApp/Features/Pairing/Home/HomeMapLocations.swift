import CoreLocation
import SwiftUI

/// The two places used to draw the map. The distance, compass and together
/// status still use the location readings themselves.
struct HomeMapLocations {
    let current: CLLocationCoordinate2D
    let partner: CLLocationCoordinate2D
    let isNear: Bool
    let partnerEdge: HorizontalEdge

    init(current: CLLocationCoordinate2D, partner: CLLocationCoordinate2D, previous: Self? = nil) {
        let (own, ownStep) = Self.location(current, after: previous?.current)
        let (other, otherStep) = Self.location(partner, after: previous?.partner)
        self.current = own
        self.partner = other

        let span = Self.distance(own, other)
        let city = CoupleMapFraming.minimumSpanMeters / CoupleMapFraming.paddingFactor
        // Crossing the edge of the city view by less than one location update
        // should not repeatedly bring the portraits together and send them apart.
        if let previous, abs(span - city) < RoutineLocationThrottle.minimumDistanceMeters {
            isNear = previous.isNear
        } else {
            isNear = span < city
        }

        let pair = HomeMapLibreView.mercatorPair(own, other)
        let points = HomeMapAvatarPoints(own: pair.own, partner: pair.partner)
        if isNear {
            partnerEdge = .trailing
        } else if let previous, !previous.isNear,
                  max(ownStep, otherStep) < span / 10,
                  abs(pair.partner.x - pair.own.x) < points.separation / 10 {
            // Almost due north or south, both ways of turning the map fit.
            // Keep the same one for small steps. A tenth of the distance
            // between the two places is about 16 points at the usual zoom.
            partnerEdge = previous.partnerEdge
        } else {
            partnerEdge = points.partnerOuterEdge
        }
    }

    private static func location(
        _ latest: CLLocationCoordinate2D, after displayed: CLLocationCoordinate2D?
    ) -> (CLLocationCoordinate2D, CLLocationDistance) {
        guard let displayed else { return (latest, .infinity) }
        let step = distance(displayed, latest)
        return step < RoutineLocationThrottle.minimumDistanceMeters ? (displayed, 0) : (latest, step)
    }

    private static func distance(_ lhs: CLLocationCoordinate2D, _ rhs: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: lhs.latitude, longitude: lhs.longitude)
            .distance(from: CLLocation(latitude: rhs.latitude, longitude: rhs.longitude))
    }
}
