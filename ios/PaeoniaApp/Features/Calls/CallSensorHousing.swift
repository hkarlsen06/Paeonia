import CoreGraphics

/// The camera housing in the top edge of an upright phone: the Dynamic Island or the notch. iOS has no public
/// frame for it, so its size comes from the phone, by the top safe area and the display's width: a top safe area
/// of 54 pt or more is an island's, a shorter one a notch's, and none is a phone without either. The sizes are
/// Apple's published ones, and a notch not listed takes the listed notches' share of the width.
nonisolated enum CallSensorHousing {
    private static let island = CGSize(width: 126, height: 37.33)
    private static let islandTop: CGFloat = 11.33
    /// The notches by display width in points.
    private static let notches: [CGFloat: CGSize] = [
        375: CGSize(width: 209, height: 30), 414: CGSize(width: 230, height: 33),
        390: CGSize(width: 162, height: 33), 428: CGSize(width: 162, height: 33),
    ]
    private static let notchShare: CGFloat = 0.5

    /// The housing on a `display` of that size upright, with the top safe area `safeTop`, or nil.
    static func rect(display: CGSize, safeTop: CGFloat) -> CGRect? {
        let width = display.width
        guard safeTop > 24, width < min(display.height, 600) else { return nil }
        if safeTop >= 54 {
            return CGRect(x: (width - island.width) / 2, y: islandTop, width: island.width, height: island.height)
        }
        let size = notches.first { abs($0.key - width) < 1 }?.value
            ?? CGSize(width: width * notchShare, height: safeTop - 14)
        return CGRect(x: (width - size.width) / 2, y: 0, width: size.width, height: size.height)
    }
}
