import Foundation
import PencilKit
import Testing
@testable import PaeoniaApp

@MainActor
struct WidgetDrawingDraftFailureTests {
    @Test func failedDrawingAndDescriptionWriteSurvivesNavigationThenRetryMakesItDurable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // A regular file cannot contain the owner's draft directory.
        try Data([1]).write(to: directory)
        let store = FileWidgetDrawingDraftStore(directoryURL: directory)
        let owner = UUID()
        let couple = UUID()
        let original = makeNonEmptyDrawing(seed: 72)
        func model() -> WidgetDrawingViewModel {
            WidgetDrawingViewModel(
                ownerUserID: owner, coupleID: couple,
                service: WidgetCanvasServiceSpy(), uploader: WidgetCanvasUploadSpy(), draftStore: store
            )
        }
        let first = model()
        first.updateDrawing(original)
        first.updateAccessibilityText("A heart under the moon")
        first.persistDraftIfNeeded()
        #expect(first.draftSaveFailed)
        let reopened = model()
        await reopened.loadSavedDrawingIfNeeded()
        #expect(reopened.drawing.strokes.map(\.renderBounds) == original.strokes.map(\.renderBounds))
        #expect(reopened.accessibilityText == "A heart under the moon")
        #expect(reopened.draftSaveFailed)
        try FileManager.default.removeItem(at: directory)
        reopened.retryDraftSave()
        #expect(!reopened.draftSaveFailed)
        let freshStore = FileWidgetDrawingDraftStore(directoryURL: directory)
        let key = WidgetDrawingDraftKey(ownerUserID: owner, coupleID: couple)
        let durable = try #require(freshStore.draft(for: key))
        #expect(try PKDrawing(data: durable).strokes.map(\.renderBounds) == original.strokes.map(\.renderBounds))
        #expect(freshStore.description(for: key) == "A heart under the moon")
    }

    @Test func aDraftThatCouldNotBeReadSurvivesLeavingTheCanvasAndComesBack() async throws {
        let locked = try LockedDraft()
        defer { locked.remove() }
        let model = locked.model()
        await model.loadSavedDrawingIfNeeded()
        #expect(model.drawing.strokes.isEmpty)
        model.persistDraftIfNeeded()

        try locked.unlock()
        await model.loadSavedDrawingIfNeeded()
        #expect(model.drawing.strokes.map(\.renderBounds) == locked.drawing.strokes.map(\.renderBounds))
        #expect(model.accessibilityText == "A boat")
    }

    @Test func aDraftThatCouldNotBeReadGoesAsideForStrokesDrawnBeforeItCould() async throws {
        let locked = try LockedDraft()
        defer { locked.remove() }
        let model = locked.model()
        await model.loadSavedDrawingIfNeeded()
        let drawn = makeNonEmptyDrawing(seed: 5)
        model.updateDrawing(drawn)
        model.persistDraftIfNeeded()

        try locked.unlock()
        await model.loadSavedDrawingIfNeeded()
        let reopened = locked.model()
        await reopened.loadSavedDrawingIfNeeded()
        #expect(reopened.drawing.strokes.map(\.renderBounds) == drawn.strokes.map(\.renderBounds))
        #expect(reopened.setAsideDrawing?.strokes.map(\.renderBounds) == locked.drawing.strokes.map(\.renderBounds))
    }

    @Test func descriptionWithoutStrokesIsRetainedAndPurgingPreventsAnOldScreenFromRecreatingIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data([1]).write(to: directory)
        let store = FileWidgetDrawingDraftStore(directoryURL: directory)
        let owner = UUID()
        let key = WidgetDrawingDraftKey(ownerUserID: owner, coupleID: UUID())
        let model = WidgetDrawingViewModel(
            ownerUserID: owner, coupleID: key.coupleID,
            service: WidgetCanvasServiceSpy(), uploader: WidgetCanvasUploadSpy(), draftStore: store
        )
        model.updateAccessibilityText("My next drawing")
        #expect(model.draftSaveFailed)
        #expect(store.description(for: key) == "My next drawing")
        #expect(store.draft(for: WidgetDrawingDraftKey(ownerUserID: UUID(), coupleID: key.coupleID)) == nil)
        store.clearDraft(for: owner)
        model.persistDraftIfNeeded()
        #expect(store.draft(for: key) == nil)
        #expect(store.description(for: key) == nil)
    }
}

/// A stored drawing on a locked phone. The file's mode stands in for the lock, which makes it
/// unreadable the same way.
@MainActor
private struct LockedDraft {
    let drawing = makeNonEmptyDrawing(seed: 31)
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let key = WidgetDrawingDraftKey(ownerUserID: UUID(), coupleID: UUID())
    private let file: String

    init() throws {
        try FileWidgetDrawingDraftStore(directoryURL: directory).saveDraft(
            drawing.dataRepresentation(), base: PKDrawing().paeoniaStrokeFingerprint, description: "A boat", for: key
        )
        let folder = directory.appendingPathComponent(key.ownerUserID.uuidString.lowercased())
        let name = try #require(FileManager.default.contentsOfDirectory(atPath: folder.path).first)
        file = folder.appendingPathComponent(name).path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
    }

    func unlock() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    func model() -> WidgetDrawingViewModel {
        WidgetDrawingViewModel(
            ownerUserID: key.ownerUserID, coupleID: key.coupleID,
            service: WidgetCanvasServiceSpy(), uploader: WidgetCanvasUploadSpy(),
            draftStore: FileWidgetDrawingDraftStore(directoryURL: directory)
        )
    }
}
