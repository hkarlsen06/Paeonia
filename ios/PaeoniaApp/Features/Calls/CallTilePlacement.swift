import SwiftUI

/// Puts a tile at its place on the stage, turned and rounded. Every step of a move lays the tile out
/// again, because the video inside is a UIKit view, which would jump to the end of a move that SwiftUI
/// only animates.
struct CallTilePlacement: ViewModifier, Animatable {
    /// A picture this thin is a line a camera waits in, and fades in as it opens.
    private static let openingLength: CGFloat = 8
    /// The area a picture covers before it counts as large when pictures stack on each other.
    private static let largeArea: CGFloat = 100_000

    var center: CGPoint
    var size: CGSize
    var degrees: Double
    var corners: RectangleCornerRadii
    /// A thin light edge and a shadow, so a preview stands out from the video under it.
    var isOutlined: Bool
    /// 0 for the pictures of a video that fills the stage, 1 for the previews over them.
    var layer: Double
    /// The widths of the small and the large picture of two that trade places (`VideoTile.trade`).
    var trade: ClosedRange<CGFloat>?

    var animatableData: AnimatablePair<
        AnimatablePair<CGPoint.AnimatableData, CGSize.AnimatableData>,
        AnimatablePair<Double, RectangleCornerRadii.AnimatableData>
    > {
        get {
            AnimatablePair(
                AnimatablePair(center.animatableData, size.animatableData),
                AnimatablePair(degrees, corners.animatableData))
        }
        set {
            center.animatableData = newValue.first.first
            size.animatableData = newValue.first.second
            degrees = newValue.second.first
            corners.animatableData = newValue.second.second
        }
    }

    /// Within a layer the smaller picture lies over the larger one. A picture that opens from a line
    /// therefore grows over the one that gives way, and one that closes shrinks over the one that grows.
    private var order: Double {
        layer + 0.5 / (1 + size.width * size.height / Self.largeArea)
    }

    /// A picture fades in as it opens from a line. Two that trade places fade into each other as the
    /// smaller one, which lies over the larger, passes the other's size, so the one over the other changes
    /// without a cut in what shows.
    private var opacity: Double {
        let opened = min(1, min(size.width, size.height) / Self.openingLength)
        guard let trade, trade.upperBound > trade.lowerBound else { return opened }
        let share = min(1, max(0, (size.width - trade.lowerBound) / (trade.upperBound - trade.lowerBound)))
        return opened * (share < 0.5 ? 1 - share : 1)
    }

    func body(content: Content) -> some View {
        let shape = UnevenRoundedRectangle(cornerRadii: corners, style: .continuous)
        return content
            .frame(width: max(0, size.width), height: max(0, size.height))
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(isOutlined ? 0.25 : 0)) }
            .rotationEffect(.degrees(degrees))
            .shadow(color: .black.opacity(isOutlined ? 0.35 : 0), radius: 12, y: 4)
            .position(center)
            .opacity(opacity)
            .zIndex(order)
    }
}
