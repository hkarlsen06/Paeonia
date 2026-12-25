import PencilKit
import Testing
import UIKit
@testable import PaeoniaApp

/// A draft made on a drawing that is no longer on the widgets is kept aside
/// instead of being piled on top of the new drawing.
@MainActor
struct WidgetDrawingSetAsideTests {
    private let owner = UUID()
    private let couple = UUID()

    @Test func oldDraftIsSetAsideWhenTheWidgetsChanged() async throws {
        let store = InMemoryWidgetDrawingDraftStore()
        let key = WidgetDrawingDraftKey(ownerUserID: owner, coupleID: couple)
        let oldWidget = flowDrawing(at: 10)
        let draft = PKDrawing(strokes: oldWidget.strokes + flowDrawing(at: 60).strokes)
        store.setDraft(draft.dataRepresentation(), for: key)
        store.setDraftBase(oldWidget.paeoniaStrokeFingerprint, for: key)
        let newWidget = flowDrawing(at: 120)

        let viewModel = makeViewModel(store: store, widget: newWidget)
        await viewModel.loadSavedDrawingIfNeeded()

        #expect(viewModel.drawing.paeoniaContentSignature == newWidget.paeoniaContentSignature)
        #expect(viewModel.setAsideDrawing?.paeoniaContentSignature == draft.paeoniaContentSignature)
        #expect(store.draft(for: key) == nil)
        // The set-aside drawing is on disk too, so closing the app keeps it.
        let setAsideKey = WidgetDrawingDraftKey(ownerUserID: owner, coupleID: couple, slot: .setAside)
        #expect(store.draft(for: setAsideKey) != nil)

        viewModel.discardSetAsideDrawing()
        #expect(viewModel.setAsideDrawing == nil)
        #expect(store.draft(for: setAsideKey) == nil)
    }

    @Test func draftWithNoRecordedBaseIsSetAside() async {
        let store = InMemoryWidgetDrawingDraftStore()
        let key = WidgetDrawingDraftKey(ownerUserID: owner, coupleID: couple)
        let draft = flowDrawing(at: 60)
        store.setDraft(draft.dataRepresentation(), for: key)

        // The base write failed, so nobody can tell what the draft builds on.
        // Setting it aside keeps it without piling it on the widget's drawing.
        let viewModel = makeViewModel(store: store, widget: flowDrawing(at: 120))
        await viewModel.loadSavedDrawingIfNeeded()

        #expect(viewModel.setAsideDrawing?.paeoniaContentSignature == draft.paeoniaContentSignature)
    }

    @Test func aDraftOnTheCurrentWidgetDrawingComesBackAfterReopening() async {
        let store = InMemoryWidgetDrawingDraftStore()
        let widget = flowDrawing(at: 10)
        let viewModel = makeViewModel(store: store, widget: widget)
        await viewModel.loadSavedDrawingIfNeeded()

        let edit = PKDrawing(strokes: widget.strokes + flowDrawing(at: 60).strokes)
        viewModel.updateDrawing(edit)
        viewModel.persistDraftIfNeeded()

        let reopened = makeViewModel(store: store, widget: widget)
        await reopened.loadSavedDrawingIfNeeded()

        #expect(reopened.drawing.paeoniaContentSignature == edit.paeoniaContentSignature)
        #expect(reopened.setAsideDrawing == nil)
    }

    private func makeViewModel(store: InMemoryWidgetDrawingDraftStore, widget: PKDrawing) -> WidgetDrawingViewModel {
        WidgetDrawingViewModel(
            ownerUserID: owner,
            coupleID: couple,
            service: canvasService(showing: widget),
            uploader: NoOpWidgetCanvasUpload(),
            draftStore: store
        )
    }
}

@MainActor
struct WidgetDrawingSetAsideRestoreTests {
    /// Bringing a drawing back used to add it on top of the canvas. It now
    /// replaces the canvas, and unsent work there is kept aside in its place.
    @Test func bringingBackReplacesTheCanvasAndSwapsUnsentWork() async {
        let store = InMemoryWidgetDrawingDraftStore()
        let owner = UUID()
        let couple = UUID()
        let key = WidgetDrawingDraftKey(ownerUserID: owner, coupleID: couple)
        let oldWidget = flowDrawing(at: 10)
        let draft = PKDrawing(strokes: oldWidget.strokes + flowDrawing(at: 60).strokes)
        store.setDraft(draft.dataRepresentation(), for: key)
        store.setDraftBase(oldWidget.paeoniaStrokeFingerprint, for: key)
        let newWidget = flowDrawing(at: 120)
        let viewModel = WidgetDrawingViewModel(
            ownerUserID: owner,
            coupleID: couple,
            service: canvasService(showing: newWidget),
            uploader: NoOpWidgetCanvasUpload(),
            draftStore: store
        )
        await viewModel.loadSavedDrawingIfNeeded()
        let newerWork = PKDrawing(strokes: newWidget.strokes + flowDrawing(at: 180).strokes)
        viewModel.updateDrawing(newerWork)

        viewModel.restoreSetAsideDrawing()

        #expect(viewModel.drawing.paeoniaContentSignature == draft.paeoniaContentSignature)
        #expect(viewModel.setAsideDrawing?.paeoniaContentSignature == newerWork.paeoniaContentSignature)

        // Bringing back again swaps them back.
        viewModel.restoreSetAsideDrawing()
        #expect(viewModel.drawing.paeoniaContentSignature == newerWork.paeoniaContentSignature)
        #expect(viewModel.setAsideDrawing?.paeoniaContentSignature == draft.paeoniaContentSignature)
    }

    @Test func nothingIsKeptAsideWhenTheCanvasOnlyShowsTheWidgets() async {
        let store = InMemoryWidgetDrawingDraftStore()
        let owner = UUID()
        let couple = UUID()
        let key = WidgetDrawingDraftKey(ownerUserID: owner, coupleID: couple)
        let draft = flowDrawing(at: 60)
        store.setDraft(draft.dataRepresentation(), for: key)
        store.setDraftBase(PKDrawing().paeoniaStrokeFingerprint, for: key)
        let viewModel = WidgetDrawingViewModel(
            ownerUserID: owner,
            coupleID: couple,
            service: canvasService(showing: flowDrawing(at: 120)),
            uploader: NoOpWidgetCanvasUpload(),
            draftStore: store
        )
        await viewModel.loadSavedDrawingIfNeeded()

        viewModel.restoreSetAsideDrawing()

        #expect(viewModel.drawing.paeoniaContentSignature == draft.paeoniaContentSignature)
        #expect(viewModel.setAsideDrawing == nil)
    }
}

/// A canvas service whose widgets show `widget`.
private func canvasService(showing widget: PKDrawing) -> WidgetCanvasServiceSpy {
    let service = WidgetCanvasServiceSpy()
    service.savedDrawingData = widget.dataRepresentation()
    return service
}
