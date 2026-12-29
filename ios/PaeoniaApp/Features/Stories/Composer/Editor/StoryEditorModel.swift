import Observation
import Photos
import PencilKit
import SwiftUI

/// The story editor's edits, what it is doing, its pen, and the shared or saved result. The
/// result is made once per set of edits, so Save and then Share make it once.
@Observable
final class StoryEditorModel {
    enum Work: Equatable {
        case idle
        case sharing
        case saving
        case remembering
    }

    let composer: StoryComposerModel
    /// The photo's or the video's upright size. Its shape and the crop decide the frame's.
    private(set) var sourceSize: CGSize
    let isVideo: Bool
    /// Stays under the photo, so the photo fades in over it and nothing behind them shows.
    let still: UIImage?
    /// The destination's `mediaMayFill`.
    let mediaMayFill: Bool
    private(set) var edits: StoryEdits
    private(set) var mode: StoryEditorMode
    /// The crop being dragged while cropping, in 0...1 of the source.
    private(set) var draftCrop: CGRect
    var accessibilityText: String
    private(set) var work = Work.idle
    /// The pen for drawing. It keeps its undo history from one drawing to the next.
    let pen = GameDrawingBoard()
    /// Drawing shows only the button that brings the tools back, so the whole photo takes
    /// strokes. It stays that way from one drawing to the next.
    var hidesDrawingTools = false
    private(set) var screen: CGSize = .zero
    /// What the color row and the slider change while words are typed.
    private(set) var textPart = StoryTextPart.words

    @ObservationIgnored private var textColor = StoryEditorColors.white
    @ObservationIgnored private var textSize = StoryTextItem.defaultSize
    @ObservationIgnored private var rendered: (edits: StoryEdits, media: StoryPostMedia)?
    private var rememberedEdits: StoryEdits?
    /// What was ticked and written in "Send to" when a link closed it.
    @ObservationIgnored var interruptedChoice: CameraSendChoice?
    @ObservationIgnored private var isDiscarded = false
    @ObservationIgnored private var drawingImageCache: (key: DrawingImageKey, image: UIImage?)?

    init(
        composer: StoryComposerModel, mediaMayFill: Bool, edits: StoryEdits = StoryEdits(),
        mode: StoryEditorMode = .idle, textPart: StoryTextPart = .words
    ) {
        self.composer = composer
        self.mediaMayFill = mediaMayFill
        still = if case let .photoOnItsWay(still) = composer.media { still } else { nil }
        switch composer.media {
        case let .photoOnItsWay(preview), let .photo(_, preview):
            sourceSize = preview.size
            isVideo = false
        case let .video(video):
            sourceSize = CGSize(width: video.prepared.width, height: video.prepared.height)
            isVideo = true
        case nil:
            sourceSize = .zero
            isVideo = false
        }
        self.edits = edits
        self.mode = mode
        self.textPart = textPart
        draftCrop = edits.crop ?? StoryEditorLayout.whole
        accessibilityText = composer.restoredAccessibilityText
        pen.onUserChange = { [weak self] drawing in self?.edits.drawing = drawing }
    }

    /// The preview sounds like the shared video. Not in `init`, which a redraw of the composer
    /// runs again for a model it throws away.
    func didAppear() {
        composer.previewPlayer.isMuted = edits.isMuted
    }

    var layout: StoryEditorLayout {
        layout(cropping: edits.crop)
    }

    private func layout(cropping crop: CGRect?) -> StoryEditorLayout {
        StoryEditorLayout(sourceSize: sourceSize, crop: crop, screen: screen, mayFill: mediaMayFill)
    }

    var editedText: StoryTextItem? {
        guard case let .editingText(id) = mode else { return nil }
        return edits.texts.first { $0.id == id }
    }

    /// The words for search and VoiceOver: a reopened post's words, then the new ones.
    var caption: String {
        ([composer.restoredCaption] + edits.texts.map(\.text))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Nothing would be lost by throwing the media away: no words, no drawing, no description.
    var isUntouched: Bool {
        edits.isEmpty && accessibilityText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The real photo decides the shape. The still has the same one, unless the phone turned between them.
    func photoCame() {
        guard case let .photo(_, picture) = composer.media, picture.size.height > 0, sourceSize.height > 0,
              abs(picture.size.width / picture.size.height - sourceSize.width / sourceSize.height) > 0.01
        else { return }
        sourceSize = picture.size
        let frameSize = layout.frame.size
        edits = edits.resized(to: frameSize)
        syncPen()
    }

    /// The screen changed size, such as an iPad turning. The drawing follows the frame.
    func screenDidChange(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != screen else { return }
        screen = size
        let frameSize = layout.frame.size
        guard frameSize != edits.frameSize else { return }
        edits = edits.resized(to: frameSize)
        syncPen()
    }

    /// The pen scales its strokes and undo history by the side it is given, which works for a
    /// frame of any shape when it is the width. A drawing changed in another way replaces its own.
    private func syncPen() {
        pen.canvasDidLayout(side: edits.frameSize.width)
        if pen.drawing != edits.drawing {
            pen.replace(with: edits.drawing)
        }
    }

    // MARK: - Drawing

    func startDrawing() {
        guard mode == .idle else { return }
        mode = .drawing
    }

    /// Reads the canvas once more, because the eraser can change the drawing after the last stroke.
    func finishDrawing() {
        guard mode == .drawing else { return }
        pen.refreshDrawingFromCanvas()
        edits.drawing = pen.drawing
        mode = .idle
    }

    /// The drawing as a picture over the frame, while the canvas is not up.
    func drawingImage(scale: CGFloat) -> UIImage? {
        guard !edits.drawing.strokes.isEmpty else { return nil }
        let key = DrawingImageKey(drawing: edits.drawing, size: edits.frameSize, scale: scale)
        if let drawingImageCache, drawingImageCache.key == key { return drawingImageCache.image }
        let image = StoryRender.drawingImage(edits.drawing, size: edits.frameSize, scale: scale)
        drawingImageCache = (key, image)
        return image
    }

    // MARK: - Crop

    func startCropping() {
        guard mode == .idle else { return }
        draftCrop = edits.crop ?? StoryEditorLayout.whole
        mode = .cropping
    }

    func setDraftCrop(_ crop: CGRect) {
        draftCrop = crop
    }

    func resetCrop() {
        draftCrop = StoryEditorLayout.whole
    }

    /// Makes the kept part smaller or bigger around its middle, for VoiceOver.
    func scaleDraftCrop(by factor: CGFloat) {
        let width = min(max(draftCrop.width * factor, StoryCropHandle.minimumShare), 1)
        let height = min(max(draftCrop.height * factor, StoryCropHandle.minimumShare), 1)
        draftCrop = CGRect(
            x: min(max(draftCrop.midX - width / 2, 0), 1 - width),
            y: min(max(draftCrop.midY - height / 2, 0), 1 - height),
            width: width, height: height
        )
    }

    /// The words and the drawing stay on the same part of the picture.
    func finishCropping() {
        guard mode == .cropping else { return }
        let whole = StoryEditorLayout.whole
        let isWhole = abs(draftCrop.minX) < 0.001 && abs(draftCrop.minY) < 0.001
            && abs(draftCrop.width - whole.width) < 0.001 && abs(draftCrop.height - whole.height) < 0.001
        let crop = isWhole ? nil : draftCrop
        if crop != edits.crop {
            let frameSize = layout(cropping: crop).frame.size
            edits = edits.cropped(to: crop, frameSize: frameSize)
            syncPen()
        }
        mode = .idle
    }

    // MARK: - Pinch

    /// The crop a pinch on the media starts from.
    var crop: CGRect {
        edits.crop ?? StoryEditorLayout.whole
    }

    /// True while gestures on the canvas may change the edits.
    var takesCanvasGestures: Bool {
        mode == .idle && work == .idle
    }

    /// A pinch zooms the picture in its frame, which crops it. The frame keeps its shape and
    /// the words and the drawing stay where they are on it. The spot under the fingers when
    /// the pinch started follows them, so moving both fingers moves the picture. `old` is the
    /// crop when the pinch started, and `start` and `location` are in 0...1 of the frame.
    func pinch(from old: CGRect, by scale: CGFloat, start: CGPoint, location: CGPoint) {
        guard takesCanvasGestures, scale > 0, old.width > 0, old.height > 0 else { return }
        // Out as far as the picture reaches, in as far as the crop tool goes.
        let widest = 1 / max(old.width, old.height)
        let narrowest = StoryCropHandle.minimumShare / min(old.width, old.height)
        let factor = min(max(1 / scale, narrowest), widest)
        let size = CGSize(width: old.width * factor, height: old.height * factor)
        let spot = CGPoint(x: old.minX + start.x * old.width, y: old.minY + start.y * old.height)
        let crop = CGRect(
            x: min(max(spot.x - location.x * size.width, 0), 1 - size.width),
            y: min(max(spot.y - location.y * size.height, 0), 1 - size.height),
            width: size.width, height: size.height
        )
        edits.crop = crop.width > 0.999 && crop.height > 0.999 ? nil : crop
    }

    // MARK: - Sound

    func toggleSound() {
        edits.isMuted.toggle()
        composer.previewPlayer.isMuted = edits.isMuted
    }

    // MARK: - Share, save and discard

    /// True once the queue holds the story. The composer then closes.
    func share(to destination: any StoryComposerDestination) async -> Bool {
        await share(to: destination, as: .sharing)
    }

    private func share(to destination: any StoryComposerDestination, as kind: Work) async -> Bool {
        guard work == .idle else { return false }
        work = kind
        defer { work = .idle }
        guard let media = await renderedMedia(), isStillWanted else { return false }
        return await destination.post(media, caption: caption, accessibilityText: accessibilityText)
    }

    /// It has been sent, and a memory opens over the editor before it closes. Its buttons stay dimmed until then.
    func waitForMemory() { work = .sharing }

    /// The photo or video is in Memories the way it looks now. Another edit makes another picture.
    var isInMemories: Bool { rememberedEdits == edits }

    /// Saves it in Memories at once, with the day as its title. The editor stays open.
    func remember(with camera: CameraSendDestination) async {
        guard work == .idle, !isInMemories else { return }
        let saved = edits
        interruptedChoice = nil
        camera.choice = .memoriesOnly
        guard await share(to: camera, as: .remembering) else { return }
        rememberedEdits = saved
        camera.onRemembered()
        PaeoniaHaptics.selection()
    }

    func save() async {
        guard work == .idle else { return }
        work = .saving
        defer { work = .idle }
        guard let media = await renderedMedia(), isStillWanted else { return }
        let saver = PhotoLibrarySaver()
        let result: PhotoLibrarySaveResult
        switch media {
        case let .photo(data): result = await saver.saveImage(data)
        case let .video(video): result = await saver.saveVideo(fileURL: video.fileURL)
        }
        composer.onMessage(Self.banner(for: result, isVideo: media.isVideo))
    }

    /// False once the person threw the media away or closed the composer while it rendered.
    /// The render's file goes too.
    private var isStillWanted: Bool {
        guard composer.isClosed || isDiscarded else { return true }
        discardRender()
        return false
    }

    /// Back to the camera, with the photo or video and every file made from it deleted.
    func discard() {
        isDiscarded = true
        discardRender()
        composer.removeMedia()
    }

    /// The media as the composer holds it when nothing changed, which keeps an unedited share
    /// instant. It waits for a photo the camera is still finishing.
    private func renderedMedia() async -> StoryPostMedia? {
        guard let media = await composer.finishedMedia(), let original = media.post else { return nil }
        photoCame()
        if edits.isEmpty { return original }
        if let rendered, rendered.edits == edits { return rendered.media }
        let edits = edits
        do {
            let result = try await StoryRender.render(media, edits: edits, into: composer.directory)
            discardRender()
            rendered = (edits, result)
            return result
        } catch {
            // Closing or discarding deletes the files a render reads, so its failure then is expected.
            if !(error is CancellationError), !composer.isClosed, !isDiscarded {
                composer.onMessage(.error(message: String(localized: .storiesEditorRenderFailed)))
            }
            return nil
        }
    }

    /// A shared video was copied into the queue's folder already, so its file can go.
    private func discardRender() {
        if case let .video(video)? = rendered?.media {
            try? FileManager.default.removeItem(at: video.fileURL)
        }
        rendered = nil
    }

    private static func banner(for result: PhotoLibrarySaveResult, isVideo: Bool) -> PaeoniaBannerContent {
        switch result {
        case .saved:
            return .info(message: String(localized: .imageViewerSaved), systemImage: "square.and.arrow.down")
        case .permissionDenied where PHPhotoLibrary.authorizationStatus(for: .addOnly) == .restricted:
            return .error(message: String(localized: .imageViewerSaveRestricted))
        case .permissionDenied:
            let message: LocalizedStringResource = isVideo
                ? .videoViewerSavePermissionMessage : .imageViewerSavePermissionMessage
            return .error(message: String(localized: message))
        case .failed:
            let message: LocalizedStringResource = isVideo ? .videoViewerSaveFailed : .imageViewerSaveFailed
            return .error(message: String(localized: message))
        }
    }
}

private struct DrawingImageKey: Equatable {
    let drawing: PKDrawing
    let size: CGSize
    let scale: CGFloat
}

// MARK: - Words

extension StoryEditorModel {
    /// New words at `point`, in 0...1 of the frame, or in the middle of what the screen shows.
    func startText(at point: CGPoint?) {
        guard takesCanvasGestures else { return }
        let reachable = reachablePart
        var item = StoryTextItem(
            id: UUID(), text: "", color: textColor, size: textSize,
            center: Self.clamped(point ?? CGPoint(x: reachable.midX, y: reachable.midY), to: reachable),
            style: .defaultBand
        )
        item.center.x = 0.5
        edits.texts.append(item)
        textPart = .words
        mode = .editingText(item.id)
    }

    func editText(_ id: UUID) {
        guard takesCanvasGestures, edits.texts.contains(where: { $0.id == id }) else { return }
        textPart = .words
        mode = .editingText(id)
    }

    /// Words left empty are removed.
    func endEditing() {
        guard case let .editingText(id) = mode else { return }
        edits.texts.removeAll { $0.id == id && $0.isBlank }
        mode = .idle
    }

    func text(of id: UUID) -> String {
        edits.texts.first { $0.id == id }?.text ?? ""
    }

    /// Only the words being typed change: a field that is going away can still write, and must
    /// not empty words that are done. Nothing typed is dropped. The destination shortens the
    /// caption the words make, if it must.
    func setText(_ text: String, for id: UUID) {
        guard mode == .editingText(id) else { return }
        updateText(id) { $0.text = text }
    }

    func setTextSize(_ size: CGFloat) {
        guard case let .editingText(id) = mode else { return }
        textSize = min(max(size, StoryTextItem.sizes.lowerBound), StoryTextItem.sizes.upperBound)
        updateText(id) { $0.size = textSize }
    }

    func editWords() {
        textPart = .words
    }

    /// Shows the three styles, and the color row and the slider change the background. Words
    /// without one get the band, so there is something to change.
    func editBackground() {
        guard let item = editedText else { return }
        if item.style == .plain { setTextStyle(.band) }
        textPart = .background
    }

    /// Words without a background have nothing for the color row and the slider to change
    /// there, so they go back to the words.
    func setTextStyle(_ kind: StoryTextStyle.Kind) {
        guard case let .editingText(id) = mode, let item = editedText else { return }
        textPart = kind == .plain ? .words : .background
        guard kind != item.style.kind else { return }
        updateText(id) { item in
            switch kind {
            case .band:
                item.style = .defaultBand
                item.center.x = 0.5
                item.rotation = .zero
            case .box:
                item.style = .box(StoryTextFill(behind: item.color))
            case .plain:
                item.style = .plain
            }
        }
    }

    func setBackgroundOpacity(_ opacity: CGFloat) {
        let opacities = StoryTextFill.opacities
        updateFill { $0.opacity = min(max(opacity, opacities.lowerBound), opacities.upperBound) }
    }

    private func updateFill(_ change: (inout StoryTextFill) -> Void) {
        guard case let .editingText(id) = mode, var fill = editedText?.style.fill else { return }
        change(&fill)
        updateText(id) { $0.style = $0.style.filled(fill) }
    }

    /// Keeps the words' middle on the part of the frame the screen shows, away from its edges.
    /// Words on a band move only up and down.
    func moveText(_ id: UUID, to center: CGPoint) {
        guard takesCanvasGestures else { return }
        let reachable = reachablePart
        updateText(id) { item in
            item.center = Self.clamped(center, to: reachable)
            if item.style.isBand { item.center.x = 0.5 }
        }
    }

    /// A pinch on placed words, from their size when it started. A crop can leave words
    /// outside the usual sizes, and they don't jump back into them as the pinch starts. Words
    /// typed next start at this size too.
    func resizeText(_ id: UUID, from start: CGFloat, by scale: CGFloat) {
        guard takesCanvasGestures else { return }
        let sizes = StoryTextItem.sizes
        let size = min(max(start * scale, min(sizes.lowerBound, start)), max(sizes.upperBound, start))
        textSize = min(max(size, sizes.lowerBound), sizes.upperBound)
        updateText(id) { $0.size = size }
    }

    /// Two fingers twisting placed words. Close to level, they settle level.
    /// A band stays level.
    func rotateText(_ id: UUID, to angle: Angle) {
        guard takesCanvasGestures, edits.texts.first(where: { $0.id == id })?.style.isBand != true else { return }
        // Within -180...180 degrees, so the snap finds level from either side.
        var degrees = angle.degrees.truncatingRemainder(dividingBy: 360)
        if degrees > 180 { degrees -= 360 } else if degrees < -180 { degrees += 360 }
        let rotation = Angle.degrees(abs(degrees) < Self.levelSnap ? 0 : degrees)
        updateText(id) { $0.rotation = rotation }
    }

    /// Words turned less than this many degrees settle level.
    private static let levelSnap: Double = 4

    /// Words a finger picks up go on top of the others, where they stay.
    func raiseText(_ id: UUID) {
        guard takesCanvasGestures, edits.texts.last?.id != id,
              let index = edits.texts.firstIndex(where: { $0.id == id }) else { return }
        var texts = edits.texts
        texts.append(texts.remove(at: index))
        edits.texts = texts
    }

    /// Words dropped on the bin.
    func removeText(_ id: UUID) {
        guard takesCanvasGestures else { return }
        edits.texts.removeAll { $0.id == id }
    }

    /// Where words may be placed or moved: what the screen shows of the frame, less a margin so
    /// words never sit half off it.
    private var reachablePart: CGRect {
        layout.visiblePart(of: screen).insetBy(dx: 0.06, dy: 0.04)
    }

    /// Copies the words out and back, so no access to `edits` is open while `change` runs.
    private func updateText(_ id: UUID, _ change: (inout StoryTextItem) -> Void) {
        guard let index = edits.texts.firstIndex(where: { $0.id == id }) else { return }
        var item = edits.texts[index]
        change(&item)
        edits.texts[index] = item
    }

    private static func clamped(_ point: CGPoint, to rect: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, rect.minX), rect.maxX), y: min(max(point.y, rect.minY), rect.maxY))
    }
}

// MARK: - Color row

/// The color row sets the color of the words being typed or of their box, or the pen's.
extension StoryEditorModel: WidgetDrawingColorControlling {
    var colorChoices: [WidgetDrawingColorChoice] {
        StoryEditorColors.choices
    }

    var selectedCGColor: CGColor {
        guard let item = editedText else { return pen.selectedCGColor }
        return textPart == .background ? item.style.fill?.color ?? item.color : item.color
    }

    var selectedColorChoiceID: String? {
        let selected = DrawingColor(selectedCGColor)
        return colorChoices.first { DrawingColor($0.uiColor.cgColor) == selected }?.id
    }

    /// The eraser has no color.
    var isColorSelectionEnabled: Bool {
        mode != .drawing || pen.isColorSelectionEnabled
    }

    var drawing: PKDrawing {
        edits.drawing
    }

    func selectColorChoice(_ choice: WidgetDrawingColorChoice) {
        selectCustomColor(choice.uiColor.cgColor)
    }

    func selectCustomColor(_ color: CGColor) {
        let color = UIColor.paeoniaDrawingColor(from: color).cgColor
        switch mode {
        case let .editingText(id):
            if textPart == .background, editedText?.style.fill != nil {
                updateFill { $0.color = color }
            } else {
                textColor = color
                updateText(id) { $0.color = color }
            }
        case .drawing:
            pen.selectCustomColor(color)
        case .idle, .cropping:
            break
        }
    }
}
