import PencilKit
import Testing
import UIKit
@testable import PaeoniaApp

// The test doubles mirror async protocols, so some bodies do not await.
// swiftlint:disable async_without_await

/// Strokes racing loads and partner updates, the send status, and drafts.
@MainActor
struct WidgetDrawingSendFlowTests {
    /// A stroke drawn while the saved drawing was still loading used to be
    /// replaced by the loaded drawing when the load finished.
    @Test func strokeDrawnWhileTheSavedDrawingLoadsIsKept() async {
        let service = GatedLoadCanvasService()
        await service.setSnapshot(WidgetCanvasSnapshot(
            drawingData: flowDrawing(at: 40).dataRepresentation(),
            authorName: "Robin",
            createdAt: Date(timeIntervalSince1970: 1_000)
        ))
        await service.holdNextLoad()
        let viewModel = WidgetDrawingViewModel(service: service, uploader: FlowUploadSpy())

        let load = Task { await viewModel.loadSavedDrawingIfNeeded() }
        await service.waitUntilLoadIsHeld()
        let stroke = flowDrawing(at: 120)
        viewModel.updateDrawing(stroke)
        await service.releaseLoad()
        await load.value

        #expect(viewModel.drawing.paeoniaContentSignature == stroke.paeoniaContentSignature)
        // The loaded drawing still describes the widgets.
        #expect(viewModel.savedDrawingAuthorName == "Robin")
        #expect(viewModel.hasUnsavedEdits)
    }

    /// A partner's drawing arriving while the canvas has unsent changes takes
    /// the canvas, and the changes are kept aside to bring back. Showing both
    /// at once piled one drawing on the other.
    @Test func partnerDrawingDuringUnsentChangesSetsThemAside() async {
        let service = GatedLoadCanvasService()
        await service.setSnapshot(WidgetCanvasSnapshot(
            drawingData: flowDrawing(at: 40).dataRepresentation(),
            authorName: "Alex",
            createdAt: Date(timeIntervalSince1970: 1_000)
        ))
        let viewModel = WidgetDrawingViewModel(service: service, uploader: FlowUploadSpy())
        await viewModel.loadSavedDrawingIfNeeded()
        let edit = PKDrawing(strokes: viewModel.drawing.strokes + flowDrawing(at: 150).strokes)
        viewModel.updateDrawing(edit)

        await service.setSnapshot(WidgetCanvasSnapshot(
            drawingData: flowDrawing(at: 90).dataRepresentation(),
            authorName: "Robin",
            createdAt: Date(timeIntervalSince1970: 2_000)
        ))
        await viewModel.reloadSavedDrawingFromSyncIfSafe()

        #expect(viewModel.drawing.paeoniaContentSignature == flowDrawing(at: 90).paeoniaContentSignature)
        #expect(viewModel.setAsideDrawing?.paeoniaContentSignature == edit.paeoniaContentSignature)
        #expect(viewModel.partnerSentWhileEditing)
        #expect(viewModel.savedDrawingAuthorName == "Robin")
        #expect(!viewModel.canSave)

        viewModel.restoreSetAsideDrawing()
        #expect(viewModel.drawing.paeoniaContentSignature == edit.paeoniaContentSignature)
        #expect(viewModel.setAsideDrawing == nil)
        #expect(viewModel.canSave)
    }

    /// A partner's drawing must not replace the canvas while a finger is down
    /// for the first stroke (the canvas still looks empty then).
    @Test func partnerDrawingWaitsForTheStrokeInProgress() async {
        let service = GatedLoadCanvasService()
        let viewModel = WidgetDrawingViewModel(service: service, uploader: FlowUploadSpy())
        await viewModel.loadSavedDrawingIfNeeded()
        await service.setSnapshot(WidgetCanvasSnapshot(
            drawingData: flowDrawing(at: 90).dataRepresentation(),
            authorName: "Robin",
            createdAt: Date(timeIntervalSince1970: 2_000)
        ))

        viewModel.setDrawingStrokeInProgress(true)
        await viewModel.reloadSavedDrawingFromSyncIfSafe()
        #expect(viewModel.drawing.strokes.isEmpty)

        let stroke = flowDrawing(at: 150)
        viewModel.updateDrawing(stroke)
        viewModel.setDrawingStrokeInProgress(false)
        // Lifting the finger runs the deferred check; running it here as well
        // makes the outcome observable without waiting on that task.
        await viewModel.reloadSavedDrawingFromSyncIfSafe()

        #expect(viewModel.drawing.paeoniaContentSignature == flowDrawing(at: 90).paeoniaContentSignature)
        #expect(viewModel.setAsideDrawing?.paeoniaContentSignature == stroke.paeoniaContentSignature)
        #expect(viewModel.partnerSentWhileEditing)
    }

    /// Sending offline used to say "Sent". It now says the drawing waits for
    /// the network, and turns to sent once a background retry gets it out.
    @Test func offlineSendWaitsAndLaterReportsSent() async {
        let uploader = FlowUploadSpy()
        uploader.outcome = .waiting
        let viewModel = WidgetDrawingViewModel(service: GatedLoadCanvasService(), uploader: uploader)
        viewModel.updateDrawing(flowDrawing(at: 60))

        await viewModel.save()

        #expect(viewModel.delivery == .waiting)
        #expect(viewModel.delivery != .sent)
        #expect(!viewModel.showsWaiting)
        await viewModel.checkWaitingUpload()
        #expect(viewModel.showsWaiting)
        #expect(!viewModel.canSave)

        uploader.pendingUpload = false
        await viewModel.refreshDelivery()
        #expect(viewModel.delivery == .sent)
    }

    @Test func quickRetryNeverShowsWaiting() async {
        let uploader = FlowUploadSpy()
        uploader.outcome = .waiting
        let model = WidgetDrawingViewModel(service: GatedLoadCanvasService(), uploader: uploader)
        model.updateDrawing(flowDrawing(at: 61))
        await model.save()
        #expect(!model.confirmedSend)
        #expect(!model.showsWaiting)
        uploader.pendingUpload = false
        await model.checkWaitingUpload()
        #expect(!model.showsWaiting)
        #expect(model.confirmedSend)
        #expect(model.delivery == .sent)
    }

    @Test func privateDrawingStaysOffTheLiveConnectionWhenReturning() async {
        let connection = DrawingConnection()
        let live = WidgetLiveDrawing(connection: connection, spot: .anyPlace, front: PresenceFront())
        let model = WidgetDrawingViewModel(service: GatedLoadCanvasService(), uploader: FlowUploadSpy(), live: live)
        await model.loadSavedDrawingIfNeeded()
        model.startLive()
        #expect(connection.started)
        model.setLiveSharing(false)
        model.updateDrawing(flowDrawing(at: 60))
        model.startLive()
        #expect(!connection.started)
        #expect(live.currentDrawing?().strokes.isEmpty == true)
        model.setLiveSharing(true)
        #expect(connection.started)
        #expect(live.currentDrawing?().strokes.count == 1)
        model.stopLive()
    }

    /// The drawing is marked as not sent before it is shown locally, so a sync
    /// running at the same time cannot pull an older drawing over it.
    @Test func drawingIsMarkedNotSentBeforeItIsPublishedLocally() async {
        let uploader = FlowUploadSpy()
        let service = GatedLoadCanvasService()
        await service.recordSavesInto(uploader)
        let viewModel = WidgetDrawingViewModel(service: service, uploader: uploader)
        viewModel.updateDrawing(flowDrawing(at: 60))

        await viewModel.save()

        #expect(uploader.events == ["markPending", "publish", "send"])
    }

    // MARK: - Drafts

    @Test func restoredDraftWaitsForPermissionToShareEvenIfThePartnerArrives() async throws {
        let userID = UUID()
        let coupleID = UUID()
        let store = InMemoryWidgetDrawingDraftStore()
        let connection = DrawingConnection()
        let live = WidgetLiveDrawing(connection: connection, spot: .anyPlace, front: PresenceFront())
        let drawing = flowDrawing(at: 45)
        let draftKey = WidgetDrawingDraftKey(ownerUserID: userID, coupleID: coupleID)
        try store.saveDraft(
            drawing.dataRepresentation(), base: PKDrawing().paeoniaStrokeFingerprint,
            description: "The sun", for: draftKey
        )
        let model = WidgetDrawingViewModel(
            ownerUserID: userID, coupleID: coupleID, service: GatedLoadCanvasService(),
            uploader: FlowUploadSpy(), draftStore: store, live: live
        )
        await model.loadSavedDrawingIfNeeded()
        model.startLive()
        #expect(model.drawing.paeoniaContentSignature == drawing.paeoniaContentSignature)
        #expect(!model.sharesLive)
        #expect(!connection.started)
        #expect(live.currentDrawing?().strokes.isEmpty == true)
    }

    /// A draft holds whatever was on the canvas, which can include an
    /// ex-partner's strokes. It must never show up for another couple.
    @Test func draftFromAnotherCoupleIsNeverShown() async {
        let ownerUserID = UUID()
        let draftStore = InMemoryWidgetDrawingDraftStore()
        let firstCouple = WidgetDrawingViewModel(
            ownerUserID: ownerUserID,
            coupleID: UUID(),
            service: GatedLoadCanvasService(),
            uploader: FlowUploadSpy(),
            draftStore: draftStore
        )
        firstCouple.updateDrawing(flowDrawing(at: 60))
        firstCouple.persistDraftIfNeeded()

        let nextCouple = WidgetDrawingViewModel(
            ownerUserID: ownerUserID,
            coupleID: UUID(),
            service: GatedLoadCanvasService(),
            uploader: FlowUploadSpy(),
            draftStore: draftStore
        )
        await nextCouple.loadSavedDrawingIfNeeded()

        #expect(nextCouple.drawing.strokes.isEmpty)
    }

    /// Unpairing while the drawing screen stays open used to write the draft
    /// back right after the privacy purge removed it.
    @Test func screenOpenDuringAPurgeDoesNotWriteItsDraftBack() async {
        let ownerUserID = UUID()
        let coupleID = UUID()
        let draftStore = InMemoryWidgetDrawingDraftStore()
        let viewModel = WidgetDrawingViewModel(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            service: GatedLoadCanvasService(),
            uploader: FlowUploadSpy(),
            draftStore: draftStore
        )
        viewModel.updateDrawing(flowDrawing(at: 60))

        draftStore.clearDraft(for: ownerUserID)
        viewModel.persistDraftIfNeeded()

        #expect(draftStore.draft(for: WidgetDrawingDraftKey(ownerUserID: ownerUserID, coupleID: coupleID)) == nil)
    }

    @Test func withoutACoupleNoDraftIsKept() {
        let ownerUserID = UUID()
        let draftStore = InMemoryWidgetDrawingDraftStore()
        let viewModel = WidgetDrawingViewModel(
            ownerUserID: ownerUserID,
            service: GatedLoadCanvasService(),
            uploader: FlowUploadSpy(),
            draftStore: draftStore
        )
        viewModel.updateDrawing(flowDrawing(at: 60))

        viewModel.persistDraftIfNeeded()

        #expect(draftStore.draft(for: WidgetDrawingDraftKey(ownerUserID: ownerUserID, coupleID: UUID())) == nil)
    }

    @Test func fileDraftStoreKeepsOneDraftPerCoupleAndThePurgeRemovesAll() throws {
        let directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WidgetDrawingSendFlowTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let store = FileWidgetDrawingDraftStore(directoryURL: directoryURL)
        let ownerUserID = UUID()
        let firstKey = WidgetDrawingDraftKey(ownerUserID: ownerUserID, coupleID: UUID())
        let secondKey = WidgetDrawingDraftKey(ownerUserID: ownerUserID, coupleID: UUID())

        try store.saveDraft(Data([0x01]), base: "", description: "", for: firstKey)
        try store.saveDraft(Data([0x02]), base: "", description: "", for: secondKey)
        #expect(store.draft(for: firstKey) == Data([0x01]))
        #expect(store.draft(for: secondKey) == Data([0x02]))

        store.clearDraft(for: ownerUserID)

        #expect(store.draft(for: firstKey) == nil)
        #expect(store.draft(for: secondKey) == nil)
    }
}

// MARK: - The first load

extension WidgetDrawingSendFlowTests {
    @Test(arguments: [false, true])
    func aStoredDraftOutlivesWhateverHappensDuringTheFirstLoad(drawsMeanwhile: Bool) async throws {
        let key = WidgetDrawingDraftKey(ownerUserID: UUID(), coupleID: UUID())
        let store = InMemoryWidgetDrawingDraftStore()
        let service = GatedLoadCanvasService()
        let onWidgets = flowDrawing(at: 20)
        let draft = flowDrawing(at: 45)
        await service.setSnapshot(
            WidgetCanvasSnapshot(drawingData: onWidgets.dataRepresentation(), authorName: nil, createdAt: nil)
        )
        try store.saveDraft(
            draft.dataRepresentation(), base: onWidgets.paeoniaStrokeFingerprint, description: "", for: key
        )
        let model = WidgetDrawingViewModel(
            ownerUserID: key.ownerUserID, coupleID: key.coupleID,
            service: service, uploader: FlowUploadSpy(), draftStore: store
        )
        await service.holdNextLoad()
        let loading = Task { await model.loadSavedDrawingIfNeeded() }
        await service.waitUntilLoadIsHeld()
        let drawn = flowDrawing(at: 70)
        if drawsMeanwhile { model.updateDrawing(drawn) }
        // A sync lands, then the person leaves the canvas.
        await model.reloadSavedDrawingFromSyncIfSafe()
        model.persistDraftIfNeeded()
        #expect(store.draft(for: key) == draft.dataRepresentation())

        await service.releaseLoad()
        await loading.value
        let shown = drawsMeanwhile ? drawn : draft
        #expect(model.drawing.paeoniaContentSignature == shown.paeoniaContentSignature)
        #expect(model.setAsideDrawing?.paeoniaContentSignature
            == (drawsMeanwhile ? draft.paeoniaContentSignature : nil))
    }

    @Test func drawingTogetherStartsOnceALateFirstLoadIsDone() async {
        let connection = DrawingConnection()
        let live = WidgetLiveDrawing(connection: connection, spot: .anyPlace, front: PresenceFront())
        let service = GatedLoadCanvasService()
        let model = WidgetDrawingViewModel(service: service, uploader: FlowUploadSpy(), live: live)
        await service.holdNextLoad()
        let loading = Task { await model.loadSavedDrawingIfNeeded() }
        await service.waitUntilLoadIsHeld()
        model.startLive()
        #expect(!connection.started)

        await service.releaseLoad()
        await loading.value
        #expect(connection.started)
        model.stopLive()
    }
}

private func flowDrawing(at origin: CGFloat) -> PKDrawing {
    let locations = [CGPoint(x: origin, y: origin), CGPoint(x: origin + 10, y: origin + 10)]
    let points = locations.enumerated().map { index, location in
        PKStrokePoint(
            location: location,
            timeOffset: TimeInterval(index) * 0.01,
            size: CGSize(width: 4, height: 4),
            opacity: 1,
            force: 1,
            azimuth: 0,
            altitude: 0
        )
    }
    // A distinct creation time per origin keeps stroke keys apart.
    let createdAt = Date(timeIntervalSinceReferenceDate: 800_000_000 + origin)
    let path = PKStrokePath(controlPoints: points, creationDate: createdAt)
    return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: path)])
}

private final class FlowUploadSpy: WidgetCanvasUploading, @unchecked Sendable {
    private(set) var events: [String] = []
    var outcome: WidgetDrawingDelivery = .delivered
    var pendingUpload = false

    var hasPendingUpload: Bool {
        pendingUpload
    }

    func record(_ event: String) {
        events.append(event)
    }

    func markPending(_: WidgetDrawingUploadPayload) -> WidgetPendingUploadSnapshot? {
        events.append("markPending")
        return nil
    }

    func send(_: WidgetDrawingUploadPayload) -> WidgetDrawingDelivery {
        events.append("send")
        pendingUpload = outcome == .waiting
        return outcome
    }

    func uploadPending(_: WidgetDrawingUploadPayload) async throws {}
}

@MainActor
private final class DrawingConnection: WidgetLiveConnection {
    var started = false

    init() {
        super.init(coupleID: UUID(), ticketProvider: { _ in nil })
    }

    override func start() { started = true }
    override func stop() { started = false }
}

/// A canvas service whose load can be held open by the test.
private actor GatedLoadCanvasService: WidgetCanvasManaging {
    func capturePublicationTicket(for payload: WidgetDrawingUploadPayload) -> WidgetCanvasPublicationTicket {
        widgetPublicationTestTicket(for: payload)
    }
    func acceptPublication(_: WidgetCanvasPublicationTicket, revisionID _: UUID) {}

    private var snapshot: WidgetCanvasSnapshot?
    private var holdsNextLoad = false
    private var heldLoad: CheckedContinuation<Void, Never>?
    private var saveRecorder: FlowUploadSpy?

    func setSnapshot(_ snapshot: WidgetCanvasSnapshot?) {
        self.snapshot = snapshot
    }

    func holdNextLoad() {
        holdsNextLoad = true
    }

    func recordSavesInto(_ recorder: FlowUploadSpy) {
        saveRecorder = recorder
    }

    func waitUntilLoadIsHeld() async {
        while heldLoad == nil {
            await Task.yield()
        }
    }

    func releaseLoad() {
        heldLoad?.resume()
        heldLoad = nil
    }

    func loadSavedDrawing() async -> Data? {
        snapshot?.drawingData
    }

    func loadSavedSnapshot() async -> WidgetCanvasSnapshot? {
        if holdsNextLoad {
            holdsNextLoad = false
            await withCheckedContinuation { heldLoad = $0 }
        }
        return snapshot
    }

    func saveDrawing(_ drawingData: Data, canvasSize: CGSize, authorName: String?, createdAt: Date) async throws {
        if let saveRecorder {
            await MainActor.run { saveRecorder.record("publish") }
        }
        snapshot = WidgetCanvasSnapshot(
            drawingData: drawingData,
            authorName: authorName,
            createdAt: createdAt,
            canvasSide: canvasSize.width
        )
    }

    func saveDescribedDrawing(
        _ data: Data, canvasSize: CGSize, authorName: String?, createdAt: Date,
        revisionID _: UUID?, accessibilityText: String?, publicationID _: UUID?
    ) async throws {
        try await saveDrawing(data, canvasSize: canvasSize, authorName: authorName, createdAt: createdAt)
        snapshot?.accessibilityText = accessibilityText
    }

    func clearForPrivacy() async {
        snapshot = nil
    }
}

// swiftlint:enable async_without_await
