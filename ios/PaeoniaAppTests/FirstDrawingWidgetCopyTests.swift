import CoreGraphics
import Foundation
import Testing
@testable import PaeoniaApp

/// Sign-in puts the first drawing on the widget before the keys exist, and setting them up the
/// first time removes that copy. The app puts it back for the person's own widget.
@MainActor
struct FirstDrawingWidgetCopyTests {
    private let drawing = Data("first drawing".utf8)

    private func makeWelcome(
        canvas: WidgetCopyCanvasFake, isFirstDay: Bool = true
    ) throws -> (WelcomeFlowModel, WidgetPendingUploadSnapshot) {
        let defaults = try firstDayTestDefaults()
        let pending = WidgetPendingUploadStore(defaults: defaults)
        try pending.markPending(
            firstDayPayload("first drawing"),
            contentHash: WidgetCanvasUploadService.sha256Hex(of: drawing),
            isFirstDay: isFirstDay
        )
        let welcome = WelcomeFlowModel(
            store: InMemoryWelcomeFlowStore(),
            canvas: FirstDayCanvasFake(),
            pendingUploads: WidgetPendingUploadStore(defaults: defaults, key: WelcomeDrawingStorage.pendingUploadKey),
            widgetCanvas: canvas,
            widgetPendingUploads: pending,
            drawingDrafts: InMemoryWidgetDrawingDraftStore()
        )
        return (welcome, try #require(pending.pendingSnapshot))
    }

    @Test func aRemovedWidgetCopyIsPublishedAgainWithItsSizeAndUpload() async throws {
        let canvas = WidgetCopyCanvasFake(drawing: drawing, showing: false)
        let (welcome, pending) = try makeWelcome(canvas: canvas)

        await welcome.showFirstDrawingOnWidget(authorName: "Maja")

        let published = try #require(await canvas.published.first)
        #expect(published.data == drawing)
        #expect(published.side == 320)
        #expect(published.authorName == "Maja")
        #expect(published.publicationID == pending.publicationID)
    }

    @Test func aWidgetCopyThatIsStillThereIsLeftAlone() async throws {
        let canvas = WidgetCopyCanvasFake(drawing: drawing, showing: true)
        let (welcome, _) = try makeWelcome(canvas: canvas)

        await welcome.showFirstDrawingOnWidget(authorName: "Maja")

        #expect(await canvas.published.isEmpty)
    }

    /// Only the first drawing made before pairing belongs on a widget with no partner.
    @Test func aDrawingThatIsNotTheFirstOneIsLeftAlone() async throws {
        let canvas = WidgetCopyCanvasFake(drawing: drawing, showing: false)
        let (welcome, _) = try makeWelcome(canvas: canvas, isFirstDay: false)

        await welcome.showFirstDrawingOnWidget(authorName: "Maja")

        #expect(await canvas.published.isEmpty)
    }
}

/// A saved drawing whose widget copy is there or gone. Records what is published.
private actor WidgetCopyCanvasFake: WidgetCanvasManaging {
    struct Publication {
        let data: Data
        let side: CGFloat
        let authorName: String?
        let publicationID: UUID?
    }

    private let drawing: Data
    private let showing: Bool
    private(set) var published: [Publication] = []

    init(drawing: Data, showing: Bool) {
        self.drawing = drawing
        self.showing = showing
    }

    func loadSavedDrawing() -> Data? { drawing }

    func isShowingSavedDrawing() -> Bool { showing }

    // swiftlint:disable:next function_parameter_count
    func saveDescribedDrawing(
        _ data: Data, canvasSize: CGSize, authorName: String?, createdAt _: Date,
        revisionID _: UUID?, accessibilityText _: String?, publicationID: UUID?
    ) {
        published.append(Publication(
            data: data, side: canvasSize.width, authorName: authorName, publicationID: publicationID
        ))
    }

    func capturePublicationTicket(for payload: WidgetDrawingUploadPayload) -> WidgetCanvasPublicationTicket {
        widgetPublicationTestTicket(for: payload)
    }

    func acceptPublication(_: WidgetCanvasPublicationTicket, revisionID _: UUID) {}

    func clearForPrivacy() {}
}
