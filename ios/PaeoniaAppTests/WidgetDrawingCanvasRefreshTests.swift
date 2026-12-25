import PencilKit
import Testing
import UIKit
@testable import PaeoniaApp

/// The pixel eraser can change the canvas without a change callback.
@MainActor
struct WidgetDrawingCanvasRefreshTests {
    @Test func picksUpACanvasChangeThatHadNoCallback() {
        let viewModel = WidgetDrawingViewModel()
        let canvasView = PKCanvasView()
        viewModel.bindCanvasView(canvasView)
        viewModel.canvasDidApplyDrawing(revision: 0)

        let erased = PKDrawing(strokes: [makeRefreshStroke()])
        canvasView.drawing = erased
        viewModel.refreshDrawingFromCanvas()

        #expect(viewModel.drawing == erased)
        #expect(viewModel.hasUnsavedEdits)
    }

    @Test func ignoresTheCanvasUntilItShowsTheLatestReplace() {
        let viewModel = WidgetDrawingViewModel()
        let canvasView = PKCanvasView()
        viewModel.bindCanvasView(canvasView)
        viewModel.canvasDidApplyDrawing(revision: 0)
        canvasView.drawing = PKDrawing(strokes: [makeRefreshStroke()])

        // Clearing replaces the drawing from code. The canvas view still shows
        // the old strokes until SwiftUI updates it, so they must not come back.
        viewModel.clearCanvas()
        viewModel.refreshDrawingFromCanvas()

        #expect(viewModel.drawing.strokes.isEmpty)
    }
}

@MainActor
private func makeRefreshStroke() -> PKStroke {
    testStroke(
        through: [10, 20, 30].map { CGPoint(x: $0, y: 20) }, createdAt: Date(), ink: PKInk(.pen, color: .red)
    )
}
