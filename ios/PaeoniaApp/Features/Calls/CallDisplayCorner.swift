import SwiftUI

/// How round a picture's corners are on a screen of its own corners' radius, so every corner is
/// concentric with the display: one on the screen's corner takes the display's radius, and one
/// inset from the screen by `m` takes the display's radius less `m`, never less than the small radius a
/// corner takes across a gap.
nonisolated enum CallDisplayCorner {
    /// The display corner radii of Apple's phones, by screen size in points, as published by device
    /// teardowns and measured on the simulators. iOS has no public value for it. A screen not listed
    /// is rounded at the share of its width that the listed phones have, and a tablet at its own radius.
    private struct Phone {
        let size: CGSize
        let radius: CGFloat

        init(_ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) {
            size = CGSize(width: width, height: height)
            self.radius = radius
        }
    }

    private static let phones = [
        Phone(402, 874, 62), Phone(440, 956, 62), Phone(393, 852, 55), Phone(430, 932, 55), Phone(428, 926, 53.33),
        Phone(390, 844, 47.33), Phone(414, 896, 41.5), Phone(375, 812, 39), Phone(360, 780, 44), Phone(375, 667, 0),
        Phone(320, 568, 0),
    ]
    private static let tablet: CGFloat = 18
    private static let phoneShare: CGFloat = 0.14

    /// The radius of the display that `screen` is the size of, whichever way it is held.
    static func radius(of screen: CGSize) -> CGFloat {
        let (short, long) = (min(screen.width, screen.height), max(screen.width, screen.height))
        if let phone = phones.first(where: { abs($0.size.width - short) < 1 && abs($0.size.height - long) < 1 }) {
            return phone.radius
        }
        return short >= 600 ? tablet : short * phoneShare
    }

    /// The radius of each corner of `frame` on a `screen` whose display corners have radius `display`.
    static func radii(of frame: CGRect, in screen: CGRect, display: CGFloat, small: CGFloat) -> RectangleCornerRadii {
        func radius(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
            let inset = max(x, y)
            return inset < 0.5 ? display : max(small, display - inset)
        }
        let (left, top) = (frame.minX - screen.minX, frame.minY - screen.minY)
        let (right, bottom) = (screen.maxX - frame.maxX, screen.maxY - frame.maxY)
        return RectangleCornerRadii(
            topLeading: radius(left, top), bottomLeading: radius(left, bottom),
            bottomTrailing: radius(right, bottom), topTrailing: radius(right, top))
    }
}

nonisolated extension RectangleCornerRadii {
    init(uniform radius: CGFloat) {
        self.init(topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius)
    }
}
