import CoreGraphics

/// Tells a double-tap from two single taps without making the first tap wait: each tap acts at once,
/// and a second tap within `interval` and `distance` of the first also counts as a double-tap. A
/// double-tap uses both taps up, so a third tap starts over. `SpatialTapGesture(count: 2)` would
/// hold every single tap until the double-tap's time ran out.
nonisolated struct CallDoubleTap {
    static let interval: Duration = .milliseconds(300)
    static let distance: CGFloat = 40

    private var lastTap: (time: ContinuousClock.Instant, location: CGPoint)?

    /// Notes a tap at `location`, and says whether it is the second tap of a double-tap.
    mutating func isSecondTap(at location: CGPoint, now: ContinuousClock.Instant = .now) -> Bool {
        if let lastTap, now - lastTap.time <= Self.interval,
           hypot(location.x - lastTap.location.x, location.y - lastTap.location.y) <= Self.distance {
            self.lastTap = nil
            return true
        }
        lastTap = (now, location)
        return false
    }
}
