import CoreGraphics

/// The side, in points, of the square a widget drawing was drawn in. Each drawing
/// carries the side its author's phone sent, and a preview's bitmap is sized from it,
/// so the app and the widget never trust it past `range`. The server refuses a side
/// outside the same range.
package nonisolated enum WidgetCanvasSide {
    package static let range: ClosedRange<Double> = 1...4_096
    /// A preview renders at the canvas's own side when that is bigger than the preview,
    /// so thin lines stay sharp, but never above this. Every phone and iPad canvas fits.
    static let maxRenderedSide: CGFloat = 1_024

    package static func clamped(_ side: Double) -> Double {
        side.isNaN ? range.lowerBound : min(max(side, range.lowerBound), range.upperBound)
    }

    /// The scale for `PKDrawing.image(from:scale:)` that renders a canvas of `canvasSide`
    /// points for a preview `pixelWidth` pixels wide. The bitmap's side is the larger of
    /// the two, up to `maxRenderedSide` or `pixelWidth`, whichever is larger.
    package static func renderScale(canvasSide: CGFloat, pixelWidth: CGFloat) -> CGFloat {
        let side = CGFloat(clamped(Double(canvasSide)))
        let renderedSide = min(max(side, pixelWidth), max(pixelWidth, maxRenderedSide))
        return renderedSide / side
    }
}
