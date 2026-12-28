import AVFoundation
import PencilKit
import SwiftUI

/// The composer's second step, over a taken or picked photo or video. It shows the media as
/// the destination's viewer will (`StoryComposerDestination.mediaMayFill`), and the keyboard
/// never moves it. A tap puts words where it lands, a pinch crops, the rail on the right draws,
/// crops and turns a video's sound off, and a swipe down throws the media away. Words move with
/// one finger, change size with two, and go away in the bin. Every touch goes through one
/// gesture surface (`StoryCanvasGestureSurface`). Share makes the result (`StoryRender`) and
/// hands it to the queue, and Save puts the same result in Photos.
struct StoryEditorView: View {
    let model: StoryComposerModel
    let destination: any StoryComposerDestination
    let partnerName: String
    /// The line above Share (`StoryComposerDestination.explainer`).
    let explainer: LocalizedStringResource?
    /// In the camera tab the buttons take the live camera's and the tab bar's places.
    let isInCameraTab: Bool
    /// Called once the story is posted. The composer then closes.
    let onPosted: () -> Void

    @State private var editor: StoryEditorModel
    @State private var isShowingDescription = false
    @State private var isPickingPlaces = false
    @State private var isSent = false
    @State private var isConfirmingDiscard = false
    /// How far a swipe down has moved the media.
    @State private var dismissal: CGFloat = 0
    /// Letting go now throws the media away. It turns off a little above where it turned on,
    /// so a finger resting on the line doesn't buzz.
    @State private var isPastDismissal = false
    /// Where each label's touch area is, in window points.
    @State private var wordFrames: [UUID: CGRect] = [:]
    /// The words under a move or a resize, as they were when it started.
    @State private var wordsStart: StoryTextItem?
    /// Words that one finger moves. The bin shows while they move.
    @State private var movingID: UUID?
    @State private var binFrame = CGRect.zero
    @State private var isOverBin = false
    /// The crop when a pinch on the media started.
    @State private var cropStart: CGRect?
    /// Where the words show, in window points. Words a crop left outside it can't be touched.
    @State private var overlayFrame = CGRect.zero
    /// A finger pulls the media, even while it is back where it started.
    @State private var isPulling = false
    /// The media is on its way out after a swipe down.
    @State private var isDiscarding = false
    /// The editor opens under the finger that just took the photo. A second quick press on the shutter
    /// must not write words, or send the photo in a chat.
    @State private var isSettled = false
    @FocusState private var focusedTextID: UUID?
    @Namespace private var textSpace
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `edits`, `mode` and `textPart` open the editor partway through, for developer scenarios.
    init(
        model: StoryComposerModel,
        destination: any StoryComposerDestination,
        partnerName: String,
        explainer: LocalizedStringResource? = nil,
        isInCameraTab: Bool = false,
        onPosted: @escaping () -> Void,
        edits: StoryEdits = StoryEdits(),
        mode: StoryEditorMode = .idle,
        textPart: StoryTextPart = .words
    ) {
        self.model = model
        self.destination = destination
        self.partnerName = partnerName
        self.explainer = explainer
        self.isInCameraTab = isInCameraTab
        self.onPosted = onPosted
        _editor = State(initialValue: StoryEditorModel(
            composer: model, mediaMayFill: destination.mediaMayFill, edits: edits, mode: mode, textPart: textPart
        ))
    }

    var body: some View {
        ZStack {
            stage
                .partnerOverlayRegion(.playfield, isActive: editor.mode == .cropping || editor.mode == .drawing)
                .ignoresSafeArea()
            // Behind words being typed. Always here, so it fades both ways.
            Color.black
                .opacity(editor.editedText == nil ? 0 : 0.45)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            controls
                // Out of the way while words move or change size, so the bin and the words show.
                // Only the fade, so the controls' own changes keep their transaction.
                .animation(reduceMotion ? nil : PaeoniaMotion.stateChange) { $0.opacity(wordsStart == nil ? 1 : 0) }
            if movingID != nil {
                bin
                    .transition(reduceMotion ? .opacity : .paeoniaPop)
            }
        }
        .allowsHitTesting(isSettled || editor.still == nil)
        .task {
            try? await Task.sleep(for: .milliseconds(400))
            isSettled = true
        }
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $isShowingDescription) {
            StoryDescriptionSheet(text: $editor.accessibilityText)
        }
        .sheet(isPresented: $isPickingPlaces) {
            if let camera = destination as? CameraSendDestination {
                CameraSendSheet(
                    camera: camera, isInMemories: editor.isInMemories,
                    isSending: editor.work == .sharing, isSent: isSent
                ) { close in
                    Task {
                        guard await editor.share(to: camera) else { return }
                        MemoryMoment.settle { isSent = true }
                        camera.onSent {
                            // A memory can lie over the editor by now, so the sheet closes itself.
                            close()
                            isPickingPlaces = false
                            posted()
                        }
                    }
                }
            }
        }
        .alert(Text(destination.discardTitle), isPresented: $isConfirmingDiscard) {
            Button(role: .cancel) {} label: { Text(.storiesComposerDiscardKeep) }
            Button(role: .destructive) { editor.discard() } label: { Text(.storiesComposerDiscardAction) }
                .accessibilityIdentifier("story.editor.discard")
        } message: {
            Text(.storiesComposerDiscardMessage(partnerName))
        }
        .onAppear { editor.didAppear() }
        .onChange(of: isPhotoHere) { editor.photoCame() }
        // Measured where nothing dims or replaces the picture, and only when it looks different.
        .task(id: editor.statusBarMeasurement) { await editor.measureStatusBar() }
        .darkStatusBarText(model.wantsDarkStatusBar && editor.showsPictureBehindStatusBar && dismissal == 0)
        .onChange(of: isPastDismissal) { _, isPast in
            if isPast { PaeoniaHaptics.crossedActionThreshold() }
        }
        .onChange(of: isOverBin) { _, isOver in
            if isOver { PaeoniaHaptics.selection() }
        }
        // A stroke, a crop handle or the color row may start at the left edge, a story that
        // renders can't be thrown away, and a gesture on the canvas finishes first.
        .preference(key: StoryComposerAllowsEdgeSwipeKey.self, value: isAtRest)
        // Words at the left edge move instead of closing the composer.
        .preference(key: StoryComposerWordAreasKey.self, value: wordAreas.map(\.frame))
    }

    /// Taps and drags on the canvas work only while nothing else is going on.
    private var takesGestures: Bool {
        editor.takesCanvasGestures && !destination.isPosting && !isDiscarding
    }

    /// A gesture on the canvas is under way, or the media is still on its way back.
    private var isCanvasBusy: Bool {
        isPulling || dismissal != 0 || wordsStart != nil || cropStart != nil
    }

    /// Nothing is going on: no mode, no work, and no gesture on the canvas.
    private var isAtRest: Bool {
        takesGestures && !isCanvasBusy
    }

    /// Placed words in the order they are drawn, topmost last, where they show.
    private var wordAreas: [StoryWordArea] {
        editor.edits.texts.compactMap { item in
            guard let frame = wordFrames[item.id]?.intersection(overlayFrame), !frame.isEmpty else { return nil }
            return StoryWordArea(id: item.id, frame: frame)
        }
    }

    // MARK: - Stage

    private var stage: some View {
        let layout = editor.layout
        let progress = min(dismissal / max(editor.screen.height, 1), 1)
        // A filled frame is larger than the screen. The overlay keeps it from widening the editor.
        return Color.clear.overlay(alignment: .topLeading) {
            if editor.mode != .cropping {
                ZStack(alignment: .topLeading) {
                    media(layout)
                    StoryCanvasGestureSurface(wordAreas: wordAreas, isEnabled: takesGestures, onEvent: handle)
                        .accessibilityHidden(true)
                    overlay
                        .offset(x: layout.frame.minX, y: layout.frame.minY)
                    if editor.mode == .drawing {
                        canvas
                            .frame(width: layout.frame.width, height: layout.frame.height)
                            .offset(x: layout.frame.minX, y: layout.frame.minY)
                    }
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { editor.screenDidChange($0) }
        .overlay { dismissFeedback }
        .scaleEffect(reduceMotion ? 1 : 1 - progress * 0.2)
        .offset(y: dismissal)
    }

    /// While a swipe down pulls the media, the media dims and an xmark grows over it. Past the
    /// point where letting go throws it away, the xmark pops.
    private var dismissFeedback: some View {
        let pull = min(dismissal / dismissThreshold, 1)
        return ZStack {
            Color.black.opacity(0.35 * pull)
            Image(systemName: "xmark")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .paeoniaGlassEffect(.regular, in: Circle())
                .scaleEffect(reduceMotion ? 1 : (isPastDismissal ? 1.15 : 0.7 + 0.2 * pull))
                .opacity(pull)
                .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isPastDismissal)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// How far a swipe down pulls the media before letting go throws it away.
    private var dismissThreshold: CGFloat {
        max(editor.screen.height / 4, 1)
    }

    private func media(_ layout: StoryEditorLayout) -> some View {
        mediaView
            .frame(width: layout.source.width, height: layout.source.height)
            .offset(x: layout.source.minX - layout.frame.minX, y: layout.source.minY - layout.frame.minY)
            .frame(width: layout.frame.width, height: layout.frame.height, alignment: .topLeading)
            .clipped()
            .offset(x: layout.frame.minX, y: layout.frame.minY)
            .accessibilityElement()
            .accessibilityLabel(Text(editor.isVideo ? .storiesEditorVideo : .storiesEditorPhoto))
            .accessibilityValue(mediaValue)
            .accessibilityHidden(editor.mode != .idle)
    }

    private var mediaView: some View {
        // The editor and the crop area label the photo for VoiceOver.
        ZStack {
            if let still = editor.still { Image(uiImage: still).resizable().accessibilityHidden(true) }
            finishedMedia
        }
        .animation(Self.photoArrival, value: isPhotoHere)
    }

    /// A few frames, so the change from the still is soft.
    private static let photoArrival = Animation.linear(duration: 0.12)

    private var isPhotoHere: Bool {
        if case .photo = model.media { true } else { false }
    }

    @ViewBuilder
    private var finishedMedia: some View {
        switch model.media {
        case .photoOnItsWay:
            EmptyView()
        case let .photo(_, preview):
            Image(uiImage: preview).resizable().accessibilityHidden(true).transition(.opacity)
        case .video:
            StoryPlayerLayerView(player: model.previewPlayer.player, videoGravity: .resizeAspect)
        case nil:
            Color.black
        }
    }

    private var mediaValue: Text {
        guard case let .video(video) = model.media else { return Text(verbatim: "") }
        return Text(verbatim: VideoBadge.accessibilityLabel(durationMs: video.durationMs))
    }

    private var overlay: some View {
        StoryEditsOverlay(
            edits: editor.edits,
            drawingImage: editor.mode == .drawing ? nil : editor.drawingImage(scale: displayScale)
        ) { item in
            if editor.mode != .editingText(item.id) {
                let isBinned = isOverBin && movingID == item.id
                StoryTextLabel(item: item, frameWidth: editor.edits.frameSize.width, inset: PaeoniaSpacing.space12)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { wordFrames[item.id] = $0 }
                    .scaleEffect(isBinned && !reduceMotion ? 0.5 : 1)
                    .opacity(isBinned ? 0.6 : 1)
                    .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isBinned)
                    .matchedGeometryEffect(id: item.id, in: textSpace, properties: .position)
                    // Back from typing, they show at once where the field was and move to their
                    // place, so they never blink. Removed, they fade.
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    // The gesture surface under the words takes their touches.
                    .allowsHitTesting(false)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { edit(item.id) }
                    .accessibilityAction(named: Text(.storiesEditorEditText)) { edit(item.id) }
                    .accessibilityAction(named: Text(.storiesEditorDeleteText)) { remove(item.id) }
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { overlayFrame = $0 }
        .accessibilityHidden(editor.mode != .idle)
    }

    private var canvas: some View {
        let pen = editor.pen
        return PencilKitCanvasView(
            drawing: pen.drawing,
            drawingRevision: pen.drawingRevision,
            tool: pen.canvasTool,
            onCanvasReady: pen.bindCanvasView,
            onDrawingChange: pen.updateDrawing,
            onStrokeInProgressChange: pen.setStrokeInProgress,
            onDrawingApplied: pen.canvasDidApplyDrawing,
            onFinishRendering: pen.canvasDidFinishRendering
        )
        .overlay { WidgetDrawingSizePreview(viewModel: pen) }
        .accessibilityIdentifier("story.editor.canvas")
    }

    // MARK: - Controls

    @ViewBuilder
    private var controls: some View {
        switch editor.mode {
        case .idle:
            StoryEditorIdleControls(
                editor: editor, destination: destination, partnerName: partnerName, explainer: explainer,
                isInCameraTab: isInCameraTab, isCanvasBusy: isCanvasBusy,
                isShowingDescription: $isShowingDescription,
                isPickingPlaces: $isPickingPlaces, startText: { startText(at: nil) },
                discard: requestDiscard, onPosted: posted
            )
            .opacity(1 - min(dismissal / 120, 1))
            // Nothing starts while the media is pulled away, words move or a pinch crops.
            .allowsHitTesting(!isCanvasBusy)
        case .editingText:
            StoryTextEditingControls(
                editor: editor, textSpace: textSpace, focusedTextID: $focusedTextID, endEditing: endEditing
            )
        case .drawing:
            StoryDrawingControls(editor: editor)
        case .cropping:
            StoryCropView(editor: editor) { mediaView }
        }
    }

    // MARK: - Actions

    /// The camera tab stays, so its camera comes back once the queue holds the photo or video.
    private func posted() {
        if isInCameraTab { editor.discard() }
        onPosted()
    }

    static func animate(_ reduceMotion: Bool, _ change: () -> Void) {
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange, change)
    }

    /// Edits can't be thrown away by accident.
    private func requestDiscard() {
        if editor.isUntouched { editor.discard() } else { isConfirmingDiscard = true }
    }

    private func startText(at point: CGPoint?) {
        Self.animate(reduceMotion) { editor.startText(at: point) }
    }

    /// Also VoiceOver's, so it checks that nothing else is going on.
    private func edit(_ id: UUID) {
        guard takesGestures else { return }
        Self.animate(reduceMotion) { editor.editText(id) }
    }

    private func endEditing() {
        focusedTextID = nil
        Self.animate(reduceMotion) { editor.endEditing() }
    }

    private func remove(_ id: UUID) {
        guard takesGestures else { return }
        Self.animate(reduceMotion) { editor.removeText(id) }
    }
}

// MARK: - Gestures

extension StoryEditorView {
    private func handle(_ event: StoryCanvasEvent, _ phase: StoryCanvasPhase) {
        switch event {
        case let .tap(point, target):
            tap(at: point, on: target)
        case let .move(id, translation, windowLocation):
            move(id, by: translation, finger: windowLocation, phase)
        case let .pull(translation, velocity):
            pull(translation, velocity: velocity, phase)
        case let .resize(id, change):
            resize(id, by: change, phase)
        case let .crop(scale, start, location):
            crop(by: scale, from: start, to: location, phase)
        }
    }

    /// Words open to edit. The picture gets new words where the tap lands, and the black bands
    /// around a picture that doesn't fill the screen do nothing.
    private func tap(at point: CGPoint, on target: StoryCanvasTarget) {
        switch target {
        case let .words(id):
            edit(id)
        case .media:
            let frame = editor.layout.frame
            guard frame.width > 0, frame.height > 0, frame.contains(point) else { return }
            startText(at: CGPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height))
        }
    }

    /// The words follow the finger. Let go over the bin and they are gone.
    private func move(_ id: UUID, by translation: CGSize, finger: CGPoint, _ phase: StoryCanvasPhase) {
        switch phase {
        case .began:
            editor.raiseText(id)
            wordsStart = editor.edits.texts.first { $0.id == id }
            Self.animate(reduceMotion) { movingID = id }
        case .changed:
            guard let start = wordsStart else { return }
            editor.moveText(id, to: moved(start.center, by: translation))
            // The bin has no frame until it first lays out.
            isOverBin = !binFrame.isEmpty
                && binFrame.insetBy(dx: -PaeoniaSpacing.space16, dy: -PaeoniaSpacing.space16).contains(finger)
        case .ended, .cancelled:
            // Dropped words leave the screen as they look over the bin, small. A removed view
            // keeps its last look, so `isOverBin` can change in the same update.
            if phase == .ended, isOverBin { remove(id) }
            wordsStart = nil
            isOverBin = false
            Self.animate(reduceMotion) { movingID = nil }
        }
    }

    /// Two fingers on words size and turn them from where they started, and their middle moves them.
    private func resize(_ id: UUID, by change: StoryWordChange, _ phase: StoryCanvasPhase) {
        switch phase {
        case .began:
            editor.raiseText(id)
            wordsStart = editor.edits.texts.first { $0.id == id }
        case .changed:
            guard let start = wordsStart else { return }
            editor.resizeText(id, from: start.size, by: change.scale)
            editor.rotateText(id, to: start.rotation + change.rotation)
            editor.moveText(id, to: moved(start.center, by: change.translation))
        case .ended, .cancelled:
            wordsStart = nil
        }
    }

    /// `center` moved by `translation` points, in 0...1 of the frame.
    private func moved(_ center: CGPoint, by translation: CGSize) -> CGPoint {
        let frame = editor.edits.frameSize
        guard frame.width > 0, frame.height > 0 else { return center }
        return CGPoint(x: center.x + translation.width / frame.width, y: center.y + translation.height / frame.height)
    }

    /// The media follows the finger down and shrinks a little. Past a quarter of the screen it
    /// holds back and a tap is felt. Let go there, or flick down, and it goes, as the discard
    /// button does. Edited media springs back and asks first.
    private func pull(_ translation: CGFloat, velocity: CGFloat, _ phase: StoryCanvasPhase) {
        switch phase {
        case .began:
            isPulling = true
        case .changed:
            dismissal = Self.resisted(max(0, translation), past: dismissThreshold)
            if dismissal >= dismissThreshold {
                isPastDismissal = true
            } else if dismissal < dismissThreshold - PaeoniaSpacing.space20 {
                isPastDismissal = false
            }
        case .ended:
            // A finger that turns back up before letting go keeps the media.
            let discards = (isPastDismissal && velocity > -300) || (dismissal > 60 && velocity > 800)
            endPull(discarding: discards)
        case .cancelled:
            endPull(discarding: false)
        }
    }

    private func endPull(discarding discards: Bool) {
        isPulling = false
        guard discards, editor.isUntouched else {
            isPastDismissal = false
            withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dismissal = 0 }
            if discards { isConfirmingDiscard = true }
            return
        }
        isDiscarding = true
        guard !reduceMotion else { return editor.discard() }
        withAnimation(.easeIn(duration: PaeoniaMotion.motionFast)) {
            dismissal = max(editor.screen.height, 1)
        } completion: {
            editor.discard()
        }
    }

    /// Past `limit` the media follows the finger less and less, at most `give` further.
    private static func resisted(_ pull: CGFloat, past limit: CGFloat, give: CGFloat = 64) -> CGFloat {
        guard pull > limit else { return pull }
        let over = pull - limit
        return limit + give * over / (over + give)
    }

    /// `start` and `location` are on the stage. The frame stays put while a pinch crops.
    private func crop(by scale: CGFloat, from start: CGPoint, to location: CGPoint, _ phase: StoryCanvasPhase) {
        switch phase {
        case .began:
            cropStart = editor.crop
        case .changed:
            let frame = editor.layout.frame
            guard let cropStart, frame.width > 0, frame.height > 0 else { return }
            func inFrame(_ point: CGPoint) -> CGPoint {
                CGPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
            }
            editor.pinch(from: cropStart, by: scale, start: inFrame(start), location: inFrame(location))
        case .ended, .cancelled:
            cropStart = nil
        }
    }

    /// Where moving words go to be removed. It grows while they are over it.
    private var bin: some View {
        Image(systemName: "trash")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 56, height: 56)
            .glassEffect(.regular.tint(isOverBin ? Color.paeoniaDestructive.paeoniaShade(.strong) : nil), in: Circle())
            .scaleEffect(isOverBin && !reduceMotion ? 1.2 : 1)
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isOverBin)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { binFrame = $0 }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, PaeoniaSpacing.space24)
            .allowsHitTesting(false)
            // VoiceOver removes words with their Delete action.
            .accessibilityHidden(true)
    }
}
