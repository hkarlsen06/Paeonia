import CoreLocation

nonisolated enum PartnerCompassDirection {
    /// Initial great-circle bearing, clockwise from geographic north.
    static func bearing(from origin: CLLocationCoordinate2D, to target: CLLocationCoordinate2D) -> Double? {
        guard CLLocationCoordinate2DIsValid(origin), CLLocationCoordinate2DIsValid(target) else { return nil }
        let latitude = origin.latitude * .pi / 180
        let targetLatitude = target.latitude * .pi / 180
        let longitudeDelta = (target.longitude - origin.longitude) * .pi / 180
        let east = sin(longitudeDelta) * cos(targetLatitude)
        let north = cos(latitude) * sin(targetLatitude) - sin(latitude) * cos(targetLatitude) * cos(longitudeDelta)
        // Coincident and antipodal points have no unique direction.
        guard hypot(east, north) > 1e-12 else { return nil }
        return atan2(east, north) * 180 / .pi
    }

    /// Keep successive turns within half a circle, including when crossing north.
    static func rotation(angle: Double, previous: Double?) -> Double {
        guard let previous else { return angle }
        let delta = (angle - previous).remainder(dividingBy: 360)
        return previous + delta
    }
}

/// When the Home arrow lines up with the partner: once as the phone comes within `tolerance` of them, or swings
/// across them between two readings, and again only after it has turned more than `rearm` away. Readings jitter
/// by a degree or two, so without the wider band the phone would tap over and over while held still.
nonisolated struct PartnerCompassAlignment {
    static let tolerance = 2.0
    static let rearm = 10.0

    private var isArmed = true
    private var previous: Double?

    /// The arrow's turn from straight up, in degrees, or nil without a reliable reading. True when this reading
    /// lines the arrow up.
    mutating func linesUp(direction: Double?) -> Bool {
        guard let direction else {
            previous = nil
            return false
        }
        let offset = direction.remainder(dividingBy: 360)
        defer { previous = offset }
        guard abs(offset) <= Self.rearm else {
            isArmed = true
            return false
        }
        let swungAcross = previous.map { abs($0) <= Self.rearm && ($0 < 0) != (offset < 0) } ?? false
        guard isArmed, abs(offset) <= Self.tolerance || swungAcross else { return false }
        isArmed = false
        return true
    }
}
