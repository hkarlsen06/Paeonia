import PencilKit
import SwiftUI

/// A finished drawing, all of it, on a canvas that takes no touches. The
/// drawing is at the canonical size and is scaled to `side` here, once, and
/// again only when the drawing or the size changes. Setting a drawing makes
/// PencilKit draw all of it again, and SwiftUI updates this view far more often
/// than it changes.
struct GameStaticDrawing: UIViewRepresentable {
    let drawing: PKDrawing
    /// The canvas size in points.
    let side: CGFloat

    func makeUIView(context _: Context) -> PKCanvasView {
        let canvasView = PKCanvasView()
        canvasView.configureForPaeoniaDrawingCanvas()
        canvasView.isUserInteractionEnabled = false
        canvasView.isAccessibilityElement = true
        return canvasView
    }

    func updateUIView(_ canvasView: PKCanvasView, context: Context) {
        context.coordinator.show(drawing, side: side, on: canvasView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        private var shown: (fingerprint: Int, side: CGFloat)?

        func show(_ drawing: PKDrawing, side: CGFloat, on canvasView: PKCanvasView) {
            let fingerprint = Self.fingerprint(of: drawing)
            let drawingChanged = shown?.fingerprint != fingerprint
            guard drawingChanged || shown?.side != side else {
                return
            }
            let fitted = GameCanvas.fitted(drawing, toSide: side)
            let isNewSize = shown != nil && shown?.side != side
            canvasView.drawing = isNewSize ? PKDrawing(strokes: fitted.strokes.map(\.redrawn)) : fitted
            shown = (fingerprint, side)
            if drawingChanged {
                canvasView.accessibilityLabel = DrawingGeometryDescription.text(drawing, side: GameCanvas.canonicalSide)
            }
        }

        /// Changes when a stroke is added, removed, erased into or moved. Cheaper
        /// than comparing the encoded drawings.
        private static func fingerprint(of drawing: PKDrawing) -> Int {
            var hasher = Hasher()
            for stroke in drawing.strokes {
                hasher.combine(stroke.path.creationDate)
                hasher.combine(stroke.path.count)
                hasher.combine(stroke.randomSeed)
                hasher.combine(WidgetLiveStrokeSync.signature(for: stroke))
            }
            return hasher.finalize()
        }
    }
}
