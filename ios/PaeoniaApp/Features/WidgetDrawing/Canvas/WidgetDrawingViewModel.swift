import Observation
import PencilKit
import SwiftUI
import UIKit

/// A send that did not go through, so the view can pick the banner copy. A
/// fresh id each time makes `onChange` fire on repeated failures.
struct WidgetDrawingSaveFailure: Equatable, Identifiable {
    enum Reason: Equatable {
        /// Saving on this phone failed. The drawing stays on the canvas.
        case couldNotSave
        /// The drawing has more lines than the server accepts.
        case tooBig
    }

    let id = UUID()
    var reason: Reason = .couldNotSave
}

@Observable
final class WidgetDrawingViewModel {
    /// Where the latest send stands, as the person sees it.
    enum Delivery: Equatable {
        case idle
        /// Saving here and sending to the partner.
        case sending
        /// The partner has it. Shown briefly, then back to idle.
        case sent
        /// Saved on this phone. It goes out when the phone is online again.
        case waiting
    }

    /// Used when the canvas has not laid out yet (for example, during tests).
    nonisolated static let fallbackCanvasSide: CGFloat = 320
    private static let sentConfirmationDuration: Duration = .seconds(1.8)

    let colorChoices = WidgetDrawingColorChoice.palette

    /// The drawing on the canvas. The canvas binding writes every stroke here.
    var drawing = PKDrawing() {
        didSet { drawingSignature = drawing.paeoniaContentSignature }
    }
    /// `drawing.paeoniaContentSignature`, kept up to date when `drawing` is set.
    /// The signature reads every stroke, and the screen asks for it many times
    /// per update.
    @ObservationIgnored private(set) var drawingSignature = PKDrawing().paeoniaContentSignature
    /// Bumped whenever the view model replaces the drawing itself (load, a
    /// partner's drawing, clear, resize). The canvas view pushes the drawing
    /// into PencilKit only when this changes, instead of comparing serialized
    /// bytes on every SwiftUI update.
    var drawingRevision = 0
    var selectedTool: WidgetDrawingTool = .pen
    private(set) var selectedLineStyle: InkLineStyle = .solid
    var selectedColor: Color = .paeoniaWidgetDrawing
    private(set) var selectedCGColor: CGColor = UIColor.paeoniaWidgetDrawing.cgColor
    /// The tool before the current one, for Apple Pencil's "last used" double tap.
    @ObservationIgnored private var previousTool: WidgetDrawingTool?
    /// The pen or pencil to go back to after the eraser.
    @ObservationIgnored private var lastDrawingTool: WidgetDrawingTool = .pen
    private var selectedUIColor: UIColor = .paeoniaWidgetDrawing
    var history = DrawingEditHistory()
    var canUndoDrawing: Bool { history.canUndo }
    var canRedoDrawing: Bool { history.canRedo }
    private(set) var selectedColorChoiceID: String? = "blush"
    @ObservationIgnored weak var canvasView: PKCanvasView?

    /// Slider position in `0...1`. The actual PencilKit width is derived per tool
    /// so the slider always spans the selected tool's full width range. Each
    /// tool keeps its own (`DrawingToolSizes`).
    private(set) var toolWidthFraction = DrawingToolSizes.fraction(for: .pen)
    private(set) var isAdjustingToolWidth = false

    var toolWidth: CGFloat {
        selectedTool.width(forFraction: toolWidthFraction)
    }

    var delivery: Delivery = .idle {
        didSet {
            guard delivery != oldValue else { return }
            waitingTask?.cancel()
            showsWaiting = false
            if delivery == .sending { confirmedSend = false }
            if delivery == .sent { confirmedSend = true }
            if delivery == .waiting {
                waitingTask = Task { [weak self] in
                    try? await Task.sleep(for: Self.waitingDelay)
                    guard !Task.isCancelled else { return }
                    await self?.checkWaitingUpload()
                }
            }
        }
    }
    /// A sync can finish between loading the pending marker and presenting the canvas.
    nonisolated static let waitingDelay: Duration = .seconds(2)
    @ObservationIgnored private var waitingTask: Task<Void, Never>?
    private(set) var showsWaiting = false
    private(set) var confirmedSend = false

    func checkWaitingUpload() async {
        await refreshDelivery()
        guard !Task.isCancelled, delivery == .waiting else { return }
        showsWaiting = true
    }

    /// A send is running. Sending another drawing waits for it.
    var isPublishing: Bool { delivery == .sending }
    private(set) var saveFailure: WidgetDrawingSaveFailure?
    /// The partner sent a drawing while this canvas had changes that were not
    /// sent. The canvas keeps the changes; the screen says what sending does.
    var partnerSentWhileEditing = false
    /// The user sent a drawing since the app started. The notification ask
    /// waits for this.
    @ObservationIgnored private(set) var hasSentDrawing = false
    /// Unsent work that a newer drawing on the widgets replaced on the canvas.
    /// The person can bring it back or delete it.
    var setAsideDrawing: PKDrawing?
    /// Who made the drawing that is on the widgets now, and when. Both nil
    /// until something has been saved or loaded.
    var savedDrawingAuthorName: String?
    var savedDrawingCreatedAt: Date?
    /// Signature of the drawing on the widgets, in the canvas's coordinates.
    /// Keeps Send disabled until the canvas really differs from it.
    var lastSavedDrawingSignature: Int?

    @ObservationIgnored let service: any WidgetCanvasManaging
    @ObservationIgnored let uploader: any WidgetCanvasUploading
    /// Drafts are kept per person and relationship. Without both IDs the screen
    /// keeps no draft at all, so a draft can never reach another couple.
    var draftSaveFailed = false
    var accessibilityText = ""
    var savedAccessibilityText = ""

    func updateAccessibilityText(_ text: String) {
        accessibilityText = text
        persistDraftIfNeeded()
    }

    @ObservationIgnored let draftKey: WidgetDrawingDraftKey?
    @ObservationIgnored let draftStore: any WidgetDrawingDraftStoring
    /// The store's purge count when this screen opened. A purge while the screen
    /// stays open (for example an unpair) must not get its draft written back.
    @ObservationIgnored let draftPurgeGeneration: Int
    @ObservationIgnored let authorName: String?
    /// Drawing together while the partner has the canvas open. Nil without a couple.
    let live: WidgetLiveDrawing?
    private(set) var sharesLive: Bool

    func setLiveSharing(_ enabled: Bool) {
        guard live != nil, sharesLive != enabled else { return }
        sharesLive = enabled
        if enabled {
            startLive()
        } else {
            stopLive()
        }
    }
    @ObservationIgnored var hasLoadedSavedDrawing = false
    /// The stored draft is not on the canvas yet: the first load is running, or
    /// the draft can't be read, as while the phone is locked.
    @ObservationIgnored var draftIsWaiting = false
    /// The first load is done, so strokes added from code land on top of it.
    @ObservationIgnored var hasFinishedLoading = false
    /// Strokes from another screen that join the canvas once it has loaded
    /// (`addStrokesOnceLoaded`).
    @ObservationIgnored var strokesToAdd: StrokesToAdd?
    @ObservationIgnored private var sentConfirmationTask: Task<Void, Never>?
    @ObservationIgnored var draftPersistenceTask: Task<Void, Never>?
    @ObservationIgnored let draftOrder = DraftWriteOrder()
    /// The drawing on the widgets, kept in the canvas's coordinates so its
    /// signature can be recomputed after a resize.
    @ObservationIgnored var savedBaseline: PKDrawing?
    /// The side of the square that `drawing` and `savedBaseline` are in.
    @ObservationIgnored var drawingCanvasSide: CGFloat?
    /// The side of the square the canvas has on screen right now.
    @ObservationIgnored var laidOutCanvasSide: CGFloat?
    /// A finger or pencil is on the canvas.
    var isDrawingStroke = false
    /// The `drawingRevision` the canvas view shows. Until it catches up with a
    /// replace, the canvas holds an older drawing than `drawing`.
    @ObservationIgnored var canvasDrawingRevision: Int?
    @ObservationIgnored var canvasRefreshTask: Task<Void, Never>?
    @ObservationIgnored var reloadIsWaiting = false
    @ObservationIgnored var startsLiveOnceLoaded = false

    init(
        ownerUserID: UUID? = nil,
        coupleID: UUID? = nil,
        authorName: String? = nil,
        service: any WidgetCanvasManaging = WidgetCanvasService.shared,
        uploader: any WidgetCanvasUploading = WidgetCanvasUploadServiceFactory.makeDefault(),
        draftStore: (any WidgetDrawingDraftStoring)? = nil,
        live: WidgetLiveDrawing? = nil
    ) {
        let draftStore = draftStore ?? FileWidgetDrawingDraftStore.shared
        if let ownerUserID, let coupleID {
            draftKey = WidgetDrawingDraftKey(ownerUserID: ownerUserID, coupleID: coupleID)
        } else {
            draftKey = nil
        }
        draftPurgeGeneration = ownerUserID.map { draftStore.purgeGeneration(for: $0) } ?? 0
        self.authorName = authorName
        self.service = service
        self.uploader = uploader
        self.draftStore = draftStore
        self.live = live
        sharesLive = live != nil
        live?.applyRemoteDrawing = { [weak self] drawing in
            guard let self, self.sharesLive else { return }
            self.applyPartnerLiveDrawing(drawing)
        }
        live?.currentDrawing = { [weak self] in
            guard let self, self.sharesLive else { return PKDrawing() }
            return self.latestDrawing()
        }
        live?.setAsideDrawing = { [weak self] drawing in
            guard let self, self.sharesLive else { return }
            self.setAside(drawing)
        }
        live?.savedStrokeKeys = { [weak self] in
            Set(self?.savedBaseline?.strokes.map(WidgetLiveStrokeSync.key(for:)) ?? [])
        }
    }

    var isColorSelectionEnabled: Bool {
        !selectedTool.isEraser
    }

    var isLineStyleSelectionEnabled: Bool {
        selectedTool.drawsLines
    }

    /// True when the canvas differs from the drawing on the widgets. Returns
    /// false again once edits are undone back to that drawing.
    var hasUnsavedEdits: Bool {
        drawingSignature != lastSavedDrawingSignature || accessibilityText != savedAccessibilityText
    }

    var canSave: Bool {
        !isPublishing && !drawing.strokes.isEmpty && hasUnsavedEdits
            && accessibilityText.unicodeScalars.count <= 500
    }

    /// True once there is a drawing on the widgets to describe. Independent of
    /// the canvas being empty: clearing is only an unsent edit, so the row keeps
    /// describing what the widgets still show.
    var isShowingSavedAttribution: Bool {
        lastSavedDrawingSignature != nil
            && (savedDrawingAuthorName != nil || savedDrawingCreatedAt != nil)
    }

    var canClear: Bool {
        !isPublishing && !drawing.strokes.isEmpty
    }

    /// The canvas was changed on top of the drawing on the widgets, and can go
    /// back to it.
    var canRevertToSavedDrawing: Bool {
        !isPublishing && savedBaseline != nil && hasUnsavedEdits
    }

    var canvasTool: CanvasTool {
        selectedTool.canvasTool(color: selectedUIColor, width: toolWidth, lineStyle: selectedLineStyle)
    }

    // MARK: - Tools

    func selectTool(_ tool: WidgetDrawingTool) {
        guard selectedTool != tool else {
            return
        }

        previousTool = selectedTool
        if !selectedTool.isEraser {
            lastDrawingTool = selectedTool
        }
        selectedTool = tool
        toolWidthFraction = DrawingToolSizes.fraction(for: tool)
    }

    /// Apple Pencil double tap, following the choice in Settings > Apple
    /// Pencil. The canvas has no palette to open, so the other choices switch
    /// between the drawing tool and the eraser, which is the default.
    func handlePencilDoubleTap(_ action: PencilPreferredAction) {
        if action == .ignore {
            return
        }
        if action == .switchPrevious, let previousTool {
            selectTool(previousTool)
            return
        }
        selectTool(selectedTool.isEraser ? lastDrawingTool : .eraser)
    }

    func selectColorChoice(_ choice: WidgetDrawingColorChoice) {
        guard isColorSelectionEnabled else {
            return
        }

        selectedColor = choice.color
        selectedCGColor = choice.uiColor.cgColor
        selectedUIColor = choice.uiColor
        selectedColorChoiceID = choice.id
    }

    func selectCustomColor(_ color: CGColor) {
        guard isColorSelectionEnabled else {
            return
        }

        let uiColor = UIColor.paeoniaDrawingColor(from: color)

        selectedColor = Color(uiColor: uiColor)
        selectedCGColor = uiColor.cgColor
        selectedUIColor = uiColor
        selectedColorChoiceID = nil
    }

    func updateToolWidthFraction(_ fraction: CGFloat) {
        let clampedFraction = min(max(0, fraction), 1)

        guard toolWidthFraction != clampedFraction else {
            return
        }

        toolWidthFraction = clampedFraction
        DrawingToolSizes.save(clampedFraction, for: selectedTool)
    }

    func setAdjustingToolWidth(_ isAdjusting: Bool) {
        isAdjustingToolWidth = isAdjusting
    }

    func selectLineStyle(_ style: InkLineStyle) {
        guard isLineStyleSelectionEnabled else {
            return
        }
        selectedLineStyle = style
    }
}

// MARK: - Sending

extension WidgetDrawingViewModel {
    /// Saves the drawing on this phone, shows it on both widgets, and sends it
    /// to the partner. Returns true once the drawing is saved locally.
    @discardableResult
    func save() async -> Bool {
        guard canSave else {
            return false
        }

        let sentDrawing = drawing
        let sentDescription = accessibilityText
        guard let uploadPayload = makeUploadPayload(for: sentDrawing) else {
            saveFailure = WidgetDrawingSaveFailure(reason: .tooBig)
            return false
        }

        sentConfirmationTask?.cancel()
        delivery = .sending
        saveFailure = nil
        let savedAt = Date()
        let canvasSide = uploadPayload.canvasSide

        do {
            try await savePendingDrawing(uploadPayload, at: savedAt)
        } catch {
            delivery = .idle
            saveFailure = WidgetDrawingSaveFailure()
            return false
        }

        hasSentDrawing = true
        savedAccessibilityText = sentDescription
        // The canvas can change size while saving: on iPad the rows around it
        // change height. The baseline must be in the canvas's current size, or
        // the sent drawing reads as "not sent yet".
        adoptPublishedDrawing(sentDrawing.scaled(fromSide: canvasSide, toSide: currentCanvasSide()), savedAt: savedAt)

        applyDelivery(await uploader.send(uploadPayload))
        return true
    }

    /// Mark first so a simultaneous sync cannot replace this drawing with an older one.
    private func savePendingDrawing(_ uploadPayload: WidgetDrawingUploadPayload, at savedAt: Date) async throws {
        let previousPending = try await uploader.markPending(uploadPayload)
        let canvasSide = uploadPayload.canvasSide
        do {
            try await service.saveDescribedDrawing(
                uploadPayload.drawingData,
                canvasSize: CGSize(width: canvasSide, height: canvasSide),
                authorName: authorName,
                createdAt: savedAt,
                revisionID: nil,
                accessibilityText: uploadPayload.accessibilityText,
                publicationID: uploadPayload.publicationID
            )
        } catch {
            await uploader.restorePending(previousPending, replacing: uploadPayload)
            throw error
        }
    }

    private func applyDelivery(_ outcome: WidgetDrawingDelivery) {
        switch outcome {
        case .delivered:
            showSentConfirmation()
        case .waiting:
            delivery = .waiting
        case .replaced:
            delivery = .idle
        }
    }

    /// The upload payload for `drawing`, or nil when the drawing is past the
    /// server's limits. PencilKit-derived metadata is read here, on the main
    /// actor, so the upload uses values that match the bytes being saved.
    private func makeUploadPayload(for drawing: PKDrawing) -> WidgetDrawingUploadPayload? {
        let drawingData = drawing.dataRepresentation()
        let strokeCount = drawing.strokes.count
        let pointCount = drawing.paeoniaPointCount
        guard WidgetDrawingLimits.allows(
            byteCount: drawingData.count,
            strokeCount: strokeCount,
            pointCount: pointCount
        ) else {
            return nil
        }
        return WidgetDrawingUploadPayload(
            drawingData: drawingData,
            canvasSide: currentCanvasSide(),
            strokeCount: strokeCount,
            pointCount: pointCount,
            bounds: drawing.bounds,
            accessibilityText: accessibilityText.trimmedNonEmpty
        )
    }

    /// The canvas stays usable while the save runs. The baseline is the exact
    /// drawing that was published, not strokes added meanwhile.
    private func adoptPublishedDrawing(_ sentDrawing: PKDrawing, savedAt: Date) {
        let sentSignature = sentDrawing.paeoniaContentSignature
        savedBaseline = sentDrawing
        lastSavedDrawingSignature = sentSignature
        savedDrawingAuthorName = authorName?.trimmedNonEmpty
        savedDrawingCreatedAt = savedAt
        partnerSentWhileEditing = false
        if drawingSignature == sentSignature, accessibilityText == savedAccessibilityText {
            clearDraft()
        } else {
            persistDraftIfNeeded()
        }
    }

    /// A send that was waiting for the network went out in the background.
    func refreshDelivery() async {
        guard delivery == .waiting else {
            return
        }
        if await !uploader.hasPendingUpload, delivery == .waiting {
            showSentConfirmation()
        }
    }

    private func showSentConfirmation() {
        delivery = .sent
        sentConfirmationTask?.cancel()
        sentConfirmationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.sentConfirmationDuration)
            guard !Task.isCancelled, let self, self.delivery == .sent else {
                return
            }
            self.delivery = .idle
        }
    }

    /// Empties the canvas as a local editing action. The widgets keep the last
    /// sent drawing until the next send.
    func clearCanvas() {
        applyEdit(PKDrawing())
        partnerSentWhileEditing = false
        persistDraftIfNeeded()
    }

    /// Puts the drawing on the widgets back on the canvas, as an edit that undo
    /// takes back.
    func revertToSavedDrawing() {
        guard canRevertToSavedDrawing, let savedBaseline else {
            return
        }
        accessibilityText = savedAccessibilityText
        applyEdit(savedBaseline)
        partnerSentWhileEditing = false
        persistDraftIfNeeded()
        PaeoniaHaptics.selection()
    }

    /// The paint bucket was tapped at `point`, in canvas points.
    func fill(at point: CGPoint) {
        guard let stroke = DrawingFloodFill.fillStroke(
            in: latestDrawing(),
            side: currentCanvasSide(),
            at: point,
            color: selectedUIColor
        ) else {
            return
        }
        applyEdit(PKDrawing(strokes: drawing.strokes + [stroke]))
        PaeoniaHaptics.selection()
    }
}
