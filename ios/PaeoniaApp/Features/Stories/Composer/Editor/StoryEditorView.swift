import AVFoundation
import PencilKit
import SwiftUI

/// The composer's second step, over a taken or picked photo or video. It shows the media as
/// the destination's viewer will (`StoryComposerDestination.mediaMayFill`), and the keyboard
/// never moves it. A tap puts words where it lands, a pinch crops, the rail on the right draws,
/// crops and turns a video's sound off, and a swipe down throws the media away. Share makes
/// the result (`StoryRender`) and hands it to the queue, and Save puts the same result in Photos.
struct StoryEditorView: View {
    let model: StoryComposerModel
    let destination: any StoryComposerDestination
    let partnerName: String
    /// The line above Share (`StoryComposerDestination.explainer`).
    let explainer: LocalizedStringResource?
    /// Called once the story is posted. The composer then closes.
    let onPosted: () -> Void

    @State private var editor: StoryEditorModel
    @State private var isShowingDescription = false
    @State private var isConfirmingDiscard = false
    /// How far a swipe down has moved the media.
    @State private var dismissal: CGFloat = 0
    @State private var isPinching = false
    /// A swipe down that a pinch joined never throws the media away.
    @State private var dragSawPinch = false
    @GestureState private var textDrag: TextDrag?
    @FocusState private var focusedTextID: UUID?
    @Namespace private var textSpace
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    /// A drag that starts this close to the leading edge belongs to the composer, which closes on it.
    private static let edgeWidth: CGFloat = 24

    private struct TextDrag {
        let id: UUID
        let start: CGPoint
    }

    /// `edits`, `mode` and `textPart` open the editor partway through, for developer scenarios.
    init(
        model: StoryComposerModel,
        destination: any StoryComposerDestination,
        partnerName: String,
        explainer: LocalizedStringResource?,
        onPosted: @escaping () -> Void,
        edits: StoryEdits = StoryEdits(),
        mode: StoryEditorMode = .idle,
        textPart: StoryTextPart = .words
    ) {
        self.model = model
        self.destination = destination
        self.partnerName = partnerName
        self.explainer = explainer
        self.onPosted = onPosted
        _editor = State(initialValue: StoryEditorModel(
            composer: model, mediaMayFill: destination.mediaMayFill, edits: edits, mode: mode, textPart: textPart
        ))
    }

    var body: some View {
        ZStack {
            stage
                .ignoresSafeArea()
            controls
        }
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $isShowingDescription) {
            StoryDescriptionSheet(text: $editor.accessibilityText)
        }
        .alert(Text(destination.discardTitle), isPresented: $isConfirmingDiscard) {
            Button(role: .cancel) {} label: { Text(.storiesComposerDiscardKeep) }
            Button(role: .destructive) { editor.discard() } label: { Text(.storiesComposerDiscardAction) }
                .accessibilityIdentifier("story.editor.discard")
        } message: {
            Text(.storiesComposerDiscardMessage(partnerName))
        }
        .onAppear { editor.didAppear() }
        // A call or Control Center can cut a swipe down off before it ends. The media comes back
        // unless it is already on its way out.
        .onChange(of: scenePhase) {
            if scenePhase != .active, dismissal < editor.screen.height { dismissal = 0 }
        }
        // A stroke, a crop handle or the color row may start at the left edge, and a story that
        // renders can't be thrown away.
        .preference(key: StoryComposerAllowsEdgeSwipeKey.self, value: editor.mode == .idle && editor.work == .idle)
    }

    /// Taps and drags on the media work only while nothing else is going on.
    private var takesGestures: Bool {
        editor.mode == .idle && editor.work == .idle && !destination.isPosting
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
                    tapArea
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
        .scaleEffect(1 - progress * 0.2)
        .offset(y: dismissal)
        .sensoryFeedback(.impact(weight: .medium), trigger: isPastDismissal) { _, isPast in isPast }
    }

    /// While a swipe down pulls the media, the media dims and an xmark grows over it. Past the
    /// point where letting go throws it away, the xmark pops.
    private var dismissFeedback: some View {
        let pull = min(dismissal / dismissThreshold, 1)
        return ZStack {
            Color.black.opacity(0.35 * pull)
            Image(systemName: "xmark")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .glassEffect(.regular, in: Circle())
                .scaleEffect(isPastDismissal ? 1.15 : 0.7 + 0.2 * pull)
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

    private var isPastDismissal: Bool {
        dismissal >= dismissThreshold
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

    @ViewBuilder
    private var mediaView: some View {
        switch model.media {
        case let .photo(_, preview):
            Image(uiImage: preview).resizable()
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

    /// A tap puts new words where it lands, a pinch crops, and a drag down throws the media away.
    private var tapArea: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { location in
                let frame = editor.layout.frame
                guard frame.width > 0, frame.height > 0 else { return }
                startText(at: CGPoint(
                    x: (location.x - frame.minX) / frame.width, y: (location.y - frame.minY) / frame.height
                ))
            }
            .gesture(swipeDown)
            .gesture(StoryPinchGesture(onChange: pinch, onEnd: endPinch))
            .allowsHitTesting(takesGestures)
            .accessibilityHidden(true)
    }

    private var overlay: some View {
        StoryEditsOverlay(
            edits: editor.edits,
            drawingImage: editor.mode == .drawing ? nil : editor.drawingImage(scale: displayScale)
        ) { item in
            if editor.mode != .editingText(item.id) {
                StoryTextLabel(item: item, frameWidth: editor.edits.frameSize.width, inset: PaeoniaSpacing.space12)
                    .matchedGeometryEffect(id: item.id, in: textSpace, properties: .position)
                    .transition(.opacity)
                    .onTapGesture { edit(item.id) }
                    .gesture(textMove(item))
                    .allowsHitTesting(takesGestures)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { edit(item.id) }
                    .accessibilityAction(named: Text(.storiesEditorEditText)) { edit(item.id) }
            }
        }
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
        .accessibilityIdentifier("story.editor.canvas")
    }

    // MARK: - Controls

    @ViewBuilder
    private var controls: some View {
        switch editor.mode {
        case .idle:
            StoryEditorIdleControls(
                editor: editor, destination: destination, partnerName: partnerName, explainer: explainer,
                isShowingDescription: $isShowingDescription, startText: { startText(at: nil) },
                discard: requestDiscard, onPosted: onPosted
            )
            .opacity(1 - min(dismissal / 120, 1))
            // Share can't start while the media is pulled away.
            .allowsHitTesting(dismissal == 0)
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

    static func animate(_ reduceMotion: Bool, _ change: () -> Void) {
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange, change)
    }

    /// Edits can't be thrown away by accident.
    private func requestDiscard() {
        if editor.edits.isEmpty { editor.discard() } else { isConfirmingDiscard = true }
    }

    private func startText(at point: CGPoint?) {
        Self.animate(reduceMotion) { editor.startText(at: point) }
    }

    private func edit(_ id: UUID) {
        Self.animate(reduceMotion) { editor.editText(id) }
    }

    private func endEditing() {
        focusedTextID = nil
        Self.animate(reduceMotion) { editor.endEditing() }
    }
}

// MARK: - Gestures

extension StoryEditorView {
    /// The media follows the finger down and shrinks a little. Past a quarter of the screen it
    /// holds back and a tap is felt. Let go there, or flick, and it goes, as the discard button
    /// does. Edited media springs back and asks first.
    private var swipeDown: some Gesture {
        // Global, because the media moves under the finger as it drags.
        DragGesture(minimumDistance: PaeoniaSpacing.space12, coordinateSpace: .global)
            .onChanged { value in
                guard value.startLocation.x > Self.edgeWidth else { return }
                if isPinching { dragSawPinch = true }
                guard !dragSawPinch else { return }
                dismissal = Self.resisted(max(0, value.translation.height), past: dismissThreshold)
            }
            .onEnded { value in
                if dragSawPinch { dragSawPinch = false }
                guard dismissal > 0 else { return }
                let height = max(editor.screen.height, 1)
                let discards = isPastDismissal || value.velocity.height > 800
                guard discards, editor.edits.isEmpty else {
                    withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dismissal = 0 }
                    if discards { isConfirmingDiscard = true }
                    return
                }
                guard !reduceMotion else { return editor.discard() }
                withAnimation(.easeIn(duration: PaeoniaMotion.motionFast)) {
                    dismissal = height
                } completion: {
                    editor.discard()
                }
            }
    }

    /// `start` and `location` are on the screen. The frame stays put while a pinch crops.
    private func pinch(scale: CGFloat, start: CGPoint, location: CGPoint) {
        if !isPinching {
            isPinching = true
            withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dismissal = 0 }
        }
        let frame = editor.layout.frame
        guard frame.width > 0, frame.height > 0 else { return }
        func inFrame(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
        }
        editor.pinch(by: scale, from: inFrame(start), to: inFrame(location))
    }

    private func endPinch() {
        isPinching = false
        editor.endPinch()
    }

    /// Past `limit` the media follows the finger less and less, at most `give` further.
    private static func resisted(_ pull: CGFloat, past limit: CGFloat, give: CGFloat = 64) -> CGFloat {
        guard pull > limit else { return pull }
        let over = pull - limit
        return limit + give * over / (over + give)
    }

    private func textMove(_ item: StoryTextItem) -> some Gesture {
        DragGesture(minimumDistance: PaeoniaSpacing.space4, coordinateSpace: .global)
            .updating($textDrag) { value, drag, _ in
                let frame = editor.edits.frameSize
                guard frame.width > 0, frame.height > 0 else { return }
                let start = drag.flatMap { $0.id == item.id ? $0.start : nil } ?? item.center
                drag = TextDrag(id: item.id, start: start)
                editor.moveText(item.id, to: CGPoint(
                    x: start.x + value.translation.width / frame.width,
                    y: start.y + value.translation.height / frame.height
                ))
            }
    }
}

/// Two fingers on the media. It reports where they were when the pinch started and where
/// they are now, which a SwiftUI `MagnifyGesture` does not.
private struct StoryPinchGesture: UIGestureRecognizerRepresentable {
    let onChange: (_ scale: CGFloat, _ start: CGPoint, _ location: CGPoint) -> Void
    let onEnd: () -> Void

    final class Coordinator {
        var start = CGPoint.zero
    }

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context _: Context) -> UIPinchGestureRecognizer {
        UIPinchGestureRecognizer()
    }

    func handleUIGestureRecognizerAction(_ pinch: UIPinchGestureRecognizer, context: Context) {
        let location = context.converter.localLocation
        switch pinch.state {
        case .began:
            context.coordinator.start = location
            onChange(pinch.scale, location, location)
        case .changed:
            onChange(pinch.scale, context.coordinator.start, location)
        case .ended, .cancelled, .failed:
            onEnd()
        default:
            break
        }
    }
}
