import SwiftUI

extension View {
    /// The round face of a mark on a tile's corner, solid so it stands apart from the picture it overlaps.
    /// A wider mark, such as two emoji, stretches it into a capsule. Put `paeoniaCornerMarkPlace()` after it.
    package func paeoniaCornerMarkFace() -> some View {
        frame(minWidth: 36, minHeight: 36)
            .background(.paeoniaSurfacePrimary, in: Capsule())
            .overlay { Capsule().stroke(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault) }
    }

    /// The square every mark on a tile's corner sits in the middle of, as large as a button's tap target,
    /// so a mark that takes no taps lines up with a button on the opposite corner.
    package func paeoniaCornerMarkPlace() -> some View {
        frame(minWidth: PaeoniaSpacing.compactButtonHeight, minHeight: PaeoniaSpacing.compactButtonHeight)
    }
}
