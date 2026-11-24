import SwiftUI
import UIKit

/// Shares a photo or a short video as a story, over the whole screen. It opens straight into the
/// camera (`StoryViewfinder`). A taken or picked photo or video opens in the editor
/// (`StoryEditorView`), which shares it. A swipe from the left edge of the screen closes the
/// composer, in both steps. When it holds a photo or video, the swipe asks first. A failed post
/// keeps the media and its words here, and the error shows in the banner.
struct StoryComposerView: View {
    let viewModel: StoriesViewModel
    let partnerName: String
    /// Called once the story is posted, before the composer closes. The caller plays its
    /// haptic, with the wave that follows.
    let onPosted: () -> Void

    @State private var model = StoryComposerModel()
    @State private var showsExplainer = false
    @State private var isConfirmingDiscard = false
    /// How far the left edge swipe has moved the composer to the right.
    @State private var swipeOffset: CGFloat = 0
    @State private var width: CGFloat = 0
    @State private var allowsEdgeSwipe = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    /// A swipe released this fast to the right closes, however short, in points per second.
    private static let closingSpeed: CGFloat = 800

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
            if model.media == nil {
                StoryViewfinder(model: model, onClose: requestClose)
            } else {
                StoryEditorView(
                    model: model, viewModel: viewModel, partnerName: partnerName, showsExplainer: showsExplainer
                ) {
                    onPosted()
                    dismiss()
                }
            }
        }
        // The cover hides the app's banner, so show it here too.
        .paeoniaBanner(bannerCenter)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .offset(x: swipeOffset)
        .gesture(EdgeSwipe(
            isEnabled: allowsEdgeSwipe && !viewModel.isPosting,
            onChange: { swipeOffset = $0 },
            onEnd: edgeSwipeEnded
        ))
        .onPreferenceChange(StoryComposerAllowsEdgeSwipeKey.self) { allowsEdgeSwipe = $0 }
        .accessibilityAction(.escape, requestClose)
        .preferredColorScheme(.dark)
        .alert(Text(.storiesComposerDiscardTitle), isPresented: $isConfirmingDiscard) {
            Button(role: .cancel) {} label: { Text(.storiesComposerDiscardKeep) }
            Button(role: .destructive) { dismiss() } label: { Text(.storiesComposerDiscardAction) }
                .accessibilityIdentifier("story.composer.discard")
        } message: {
            Text(.storiesComposerDiscardMessage(partnerName))
        }
        .task {
            model.onMessage = { bannerCenter.show($0) }
            await model.open()
            if let draft = viewModel.takeComposerDraft() {
                model.restore(draft.media)
                model.restoredCaption = draft.caption
                model.restoredAccessibilityText = draft.accessibilityText
            }
            model.updateCamera(isAppActive: scenePhase == .active)
        }
        .onDisappear { model.close() }
        .onChange(of: scenePhase) { _, phase in model.updateCamera(isAppActive: phase == .active) }
        .onAppear { showsExplainer = !viewModel.hasPostedBefore }
    }

    /// A photo, a video, a recording or a running post can't be thrown away by accident.
    private func requestClose() {
        guard !viewModel.isPosting else { return }
        if model.holdsMedia { isConfirmingDiscard = true } else { dismiss() }
    }

    /// Closes past a third of the screen or on a fast fling, sliding the rest of the way.
    /// Otherwise, or when the composer holds a photo or video, it springs back.
    private func edgeSwipeEnded(translation: CGFloat, velocity: CGFloat) {
        let closes = translation > 0 && (translation > width / 3 || velocity > Self.closingSpeed)
        guard closes, !model.holdsMedia, !viewModel.isPosting else {
            withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { swipeOffset = 0 }
            if closes { requestClose() }
            return
        }
        guard !reduceMotion else {
            dismiss()
            return
        }
        withAnimation(PaeoniaMotion.dragRelease, completionCriteria: .logicallyComplete) {
            swipeOffset = width
        } completion: {
            withoutCoverSlide { dismiss() }
        }
    }
}

/// False while the composer's content uses touches that start at the left edge of the screen, such
/// as drawing or moving a crop handle, so the edge swipe does not close the composer.
struct StoryComposerAllowsEdgeSwipeKey: PreferenceKey {
    static let defaultValue = true

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value && nextValue()
    }
}

/// A swipe that starts at the left edge of the screen, as its rightward travel. The system's edge
/// recognizer, so a touch anywhere else never waits for it and taps near the edge still land.
private struct EdgeSwipe: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let onChange: (CGFloat) -> Void
    let onEnd: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let swipe = UIScreenEdgePanGestureRecognizer()
        swipe.edges = .left
        swipe.delegate = context.coordinator
        return swipe
    }

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    /// Runs alongside the editor's own drags, which would otherwise take a touch at the edge first.
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }

    func updateUIGestureRecognizer(_ swipe: UIScreenEdgePanGestureRecognizer, context _: Context) {
        swipe.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ swipe: UIScreenEdgePanGestureRecognizer, context _: Context) {
        let translation = swipe.translation(in: swipe.view).x
        switch swipe.state {
        case .began, .changed:
            onChange(max(translation, 0))
        case .ended:
            onEnd(translation, swipe.velocity(in: swipe.view).x)
        default:
            onEnd(0, 0)
        }
    }
}
