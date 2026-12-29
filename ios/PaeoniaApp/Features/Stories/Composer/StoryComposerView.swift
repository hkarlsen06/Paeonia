import SwiftUI
import UIKit

/// Shares a photo or a short video over the whole screen, as a story or as a view-once message in
/// a chat (`StoryComposerDestination`). It opens straight into the camera (`StoryViewfinder`). A
/// taken or picked photo or video opens in the editor (`StoryEditorView`), which shares it. A
/// swipe to the right closes the composer: from anywhere on the camera's picture, and from the
/// left edge of the screen in both steps, since the editor's canvas takes other drags. When it
/// holds a photo or video, the swipe asks first. It slides in from the right and always leaves
/// that way, so the presenter opens it without the cover's slide up (`withoutCoverSlide`). It
/// waits off the screen until the cover has appeared and leaves the screen before the cover goes,
/// so a slide the system still gives the cover, or a wave that pictures the screen as it closes,
/// never shows it.
/// A failed post keeps the media and its words here, and the error shows in the banner.
struct StoryComposerView: View {
    let destination: any StoryComposerDestination
    let partnerName: String
    /// Called once it is posted, before the composer closes. The caller plays its haptic, with
    /// the wave that follows.
    let onPosted: () -> Void

    @State private var model = StoryComposerModel()
    @State private var cover = StoryComposerCover()
    /// Read once, so the line does not go away the moment the first story is shared.
    @State private var explainer: LocalizedStringResource?
    @State private var isConfirmingDiscard = false
    /// How far the left edge swipe has moved the composer to the right.
    @State private var swipeOffset: CGFloat = 0
    /// False until it has slid in.
    @State private var isEntered = false
    @State private var isClosing = false
    @State private var width: CGFloat = 0
    @State private var allowsEdgeSwipe = true
    @State private var wordAreas: [CGRect] = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isUnderCallScreen) private var isUnderCallScreen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    /// A swipe released this fast to the right closes, however short, in points per second.
    private static let closingSpeed: CGFloat = 800

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
            if model.media == nil {
                StoryViewfinder(
                    model: model, closeSwipe: swipe(startsAnywhere: true), onClose: requestClose,
                    isInFront: isInFront && isEntered && !isClosing
                )
            } else {
                StoryEditorView(
                    model: model, destination: destination, partnerName: partnerName, explainer: explainer
                ) {
                    onPosted()
                    close()
                }
            }
        }
        // The cover hides the app's banner, so show it here too.
        .paeoniaBanner(bannerCenter)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .offset(x: swipeOffset)
        .allowsHitTesting(isEntered && !isClosing)
        .accessibilityHidden(true, isEnabled: !isEntered || isClosing)
        // Off the right edge until it enters, measured as it draws so the first frame is right.
        .visualEffect { [isEntered, reduceMotion] content, proxy in
            content.offset(x: isEntered || reduceMotion ? 0 : proxy.size.width)
                .opacity(!isEntered && reduceMotion ? 0 : 1)
        }
        // After the cover's own appearance, so the two never move together.
        .background(AfterAppearance(cover: cover) {
            guard !isClosing else { return }
            withAnimation(reduceMotion ? PaeoniaMotion.buttonPress : Self.slide) { isEntered = true }
        })
        .gesture(swipe(startsAnywhere: false))
        .onPreferenceChange(StoryComposerAllowsEdgeSwipeKey.self) { allowsEdgeSwipe = $0 }
        .onPreferenceChange(StoryComposerWordAreasKey.self) { wordAreas = $0 }
        .accessibilityAction(.escape, requestClose)
        .preferredColorScheme(.dark)
        .alert(Text(destination.discardTitle), isPresented: $isConfirmingDiscard) {
            Button(role: .cancel) {} label: { Text(.storiesComposerDiscardKeep) }
            Button(role: .destructive) { close() } label: { Text(.storiesComposerDiscardAction) }
                .accessibilityIdentifier("story.composer.discard")
        } message: {
            Text(.storiesComposerDiscardMessage(partnerName))
        }
        .task {
            model.onMessage = { bannerCenter.show($0) }
            model.onPhotoFailed = bannerCenter.cameraPhotoFailed
            await model.open()
            guard !Task.isCancelled, !isClosing else { return }
            await destination.restoreComposerDraft { draft in
                let restored = await model.restore(draft.media) { !isClosing && destination.isCurrent }
                guard restored else { return false }
                model.restoredCaption = draft.caption
                model.restoredAccessibilityText = draft.accessibilityText
                return true
            }
            model.updateCamera(isAppActive: model.isAppActive)
        }
        .onDisappear { model.close() }
        .linksWait(while: model.holdsMedia)
        .onChange(of: isInFront, initial: true) { model.updateCamera(isAppActive: isInFront) }
        .onAppear { explainer = destination.explainer(partnerName: partnerName) }
    }

    /// Behind the app's lock and the call screen the camera rests. A video call would lose its camera to it.
    private var isInFront: Bool {
        scenePhase == .active && !AppLockModel.shared.isCovering && !isUnderCallScreen
    }

    private func swipe(startsAnywhere: Bool) -> StoryComposerSwipe {
        StoryComposerSwipe(
            startsAnywhere: startsAnywhere,
            isEnabled: allowsEdgeSwipe && !destination.isPosting && !isClosing,
            wordAreas: wordAreas,
            onChange: { if !isClosing { swipeOffset = $0 } },
            onEnd: swipeEnded
        )
    }

    /// A photo, a video, a recording or a running post can't be thrown away by accident.
    private func requestClose() {
        guard !destination.isPosting, !isClosing else { return }
        if model.holdsMedia { isConfirmingDiscard = true } else { close() }
    }

    private static let slide = PaeoniaMotion.standardCurve(duration: PaeoniaMotion.motionSlow)

    /// Slides off to the right, the way the edge swipe takes it, and only then closes the cover.
    /// A swipe goes on from the finger, so the composer itself moves on. Otherwise its picture does.
    private func close(afterSwipe: Bool = false) {
        guard !isClosing else { return }
        isClosing = true
        guard !reduceMotion, width > 0 else {
            withoutCoverSlide { dismiss() }
            return
        }
        if !afterSwipe, cover.slideOff(done: { leave(.linear(duration: 0.01)) }) { return }
        leave(afterSwipe ? PaeoniaMotion.dragRelease : Self.slide)
    }

    /// Moves the composer off, or after its picture, and closes the cover. Only the completion of a
    /// SwiftUI animation reliably closes it without the cover's own slide. Asked from the picture's
    /// completion, SwiftUI slid the empty cover down, and the wave waited half a second for that.
    private func leave(_ motion: Animation) {
        withAnimation(motion, completionCriteria: .removed) {
            swipeOffset = width
        } completion: {
            withoutCoverSlide { dismiss() }
        }
    }

    /// Closes past a third of the screen or on a fast fling, sliding the rest of the way.
    /// Otherwise, or when the composer holds a photo or video, it springs back.
    private func swipeEnded(translation: CGFloat, velocity: CGFloat) {
        guard !isClosing else { return }
        let closes = translation > 0 && (translation > width / 3 || velocity > Self.closingSpeed)
        guard closes, !model.holdsMedia, !destination.isPosting else {
            withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { swipeOffset = 0 }
            if closes { requestClose() }
            return
        }
        close(afterSwipe: true)
    }
}

extension PaeoniaBannerCenter {
    /// Shows that a photo wasn't taken, or takes the message away.
    func cameraPhotoFailed(_ hasFailed: Bool) {
        if hasFailed {
            show(.error(message: String(localized: .storiesErrorPhotoNotTaken)), for: .cameraPhoto)
        } else {
            dismiss(for: .cameraPhoto)
        }
    }
}

/// Calls `action` once the screen it is in has appeared, after any presentation slide, or at
/// once when it shows up on a screen that already has. It tells `cover` which screen that is.
private struct AfterAppearance: UIViewControllerRepresentable {
    let cover: StoryComposerCover
    let action: () -> Void

    func makeUIViewController(context _: Context) -> Controller {
        Controller(cover: cover, action: action)
    }

    func updateUIViewController(_: Controller, context _: Context) {}

    final class Controller: UIViewController {
        private let cover: StoryComposerCover
        private var action: (() -> Void)?

        init(cover: StoryComposerCover, action: @escaping () -> Void) {
            self.cover = cover
            self.action = action
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            cover.controller = sequence(first: self, next: \.parent).suffix(1).first
            action?()
            action = nil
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

/// A swipe to the right, as its travel. At the edge it is the system's edge recognizer, so a touch
/// anywhere else never waits for it and taps near the edge still land. Anywhere, it starts only
/// for one finger that moves more right than up or down. Only one of the two runs at a time.
struct StoryComposerSwipe: UIGestureRecognizerRepresentable {
    let startsAnywhere: Bool
    let isEnabled: Bool
    /// Touches on placed words move them instead, in window points.
    let wordAreas: [CGRect]
    let onChange: (CGFloat) -> Void
    let onEnd: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let swipe: UIPanGestureRecognizer
        if startsAnywhere {
            swipe = UIPanGestureRecognizer()
            swipe.maximumNumberOfTouches = 1
        } else {
            let edgeSwipe = UIScreenEdgePanGestureRecognizer()
            edgeSwipe.edges = .left
            swipe = edgeSwipe
        }
        swipe.delegate = context.coordinator
        return swipe
    }

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    /// Runs alongside other gestures, which would otherwise take a touch at the edge first, but
    /// not the story editor's, and leaves touches on placed words alone.
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var wordAreas: [CGRect] = []

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let swipe = recognizer as? UIPanGestureRecognizer, !(swipe is UIScreenEdgePanGestureRecognizer)
            else { return true }
            let velocity = swipe.velocity(in: nil)
            return velocity.x > abs(velocity.y)
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            let point = touch.location(in: nil)
            return !wordAreas.contains { $0.contains(point) }
        }

        /// The story editor's own gestures leave the edge to this one, and this one never runs
        /// alongside them, so a swipe from the edge never also crops or starts words.
        func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            !(other.delegate is StoryCanvasGestureSurface.Coordinator || other.delegate is Coordinator)
        }
    }

    func updateUIGestureRecognizer(_ swipe: UIPanGestureRecognizer, context: Context) {
        context.coordinator.wordAreas = wordAreas
        // Turning it off mid-swipe cancels it, and the cancel moves the composer, which can't
        // happen during this update.
        let isEnabled = isEnabled
        DispatchQueue.main.async {
            if swipe.isEnabled != isEnabled { swipe.isEnabled = isEnabled }
        }
    }

    func handleUIGestureRecognizerAction(_ swipe: UIPanGestureRecognizer, context _: Context) {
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
