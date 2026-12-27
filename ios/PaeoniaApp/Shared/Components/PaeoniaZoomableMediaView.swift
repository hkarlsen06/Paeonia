import AVFoundation
import SwiftUI
import UIKit

/// What one page of the full-screen viewer zooms: a photo, or a video's picture at its
/// display size.
enum PaeoniaZoomableContent {
    case image(UIImage)
    case video(AVPlayer, size: CGSize)

    fileprivate var identity: ObjectIdentifier {
        switch self {
        case let .image(image): ObjectIdentifier(image)
        case let .video(player, _): ObjectIdentifier(player)
        }
    }

    fileprivate var size: CGSize {
        switch self {
        case let .image(image): image.size
        case let .video(_, size): size
        }
    }
}

/// Pinch and double-tap zoom for one photo or video over the whole screen. A single
/// tap, once it is clearly not a double tap, calls `onTap`. Holding a photo plays its
/// `livePhoto` over it. The chat's viewer, stories and view-once pictures zoom with it.
struct PaeoniaZoomableMediaView: UIViewRepresentable {
    let content: PaeoniaZoomableContent
    let isActive: Bool
    let controls: PaeoniaImageZoomController
    let onZoomStateChanged: (Bool) -> Void
    /// Nil leaves taps to the screen around it.
    var onTap: (() -> Void)?
    /// Off for a screen whose taps and drags act at once. A tap there never waits for a second
    /// one, the screen's own gestures run on the same touches, and the zoomed picture may leave
    /// its frame, because nothing beside it has to stay in view.
    var doubleTapZooms = true
    /// Fills the frame and cuts off what does not fit, instead of showing the whole picture.
    var fills = false
    var cornerRadius: CGFloat = 0
    /// Called with true as two fingers begin to zoom, and with false as they let go.
    var onPinchChanged: (Bool) -> Void = { _ in }
    /// Fades the photo in when it arrives after a spinner. The fade runs in UIKit,
    /// because a SwiftUI transition does not animate this view in the viewer's pages.
    var fadesIn = false
    var livePhoto: PaeoniaLivePhotoPlayback?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            content: content, livePhoto: livePhoto, cornerRadius: cornerRadius, controls: controls,
            onZoomStateChanged: onZoomStateChanged, onPinchChanged: onPinchChanged, onTap: onTap
        )
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = doubleTapZooms ? ZoomScrollView() : TouchSharingZoomScrollView()
        scrollView.clipsToBounds = doubleTapZooms
        scrollView.delegate = context.coordinator
        scrollView.backgroundColor = .clear
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.bouncesZoom = true
        scrollView.decelerationRate = .fast
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.panGestureRecognizer.isEnabled = false
        scrollView.addSubview(context.coordinator.contentView)
        addGestures(to: scrollView, coordinator: context.coordinator)
        scrollView.onLayout = { [weak coordinator = context.coordinator] scrollView in
            coordinator?.layoutIfNeeded(in: scrollView)
        }
        context.coordinator.isActive = isActive
        context.coordinator.fills = fills
        context.coordinator.configure(content: content, in: scrollView, forceReset: true)
        if fadesIn {
            scrollView.alpha = 0
            UIView.animate(
                withDuration: PaeoniaMotion.motionDefault, delay: 0,
                options: [.curveEaseInOut, .allowUserInteraction]
            ) {
                scrollView.alpha = 1
            }
        }

        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onZoomStateChanged = onZoomStateChanged
        coordinator.onPinchChanged = onPinchChanged
        coordinator.onTap = onTap
        coordinator.fills = fills

        // Reset only when the page stops being the selected one. Resetting on every
        // parent update would redo the layout on each frame of a drag.
        let deactivated = coordinator.isActive && !isActive
        coordinator.isActive = isActive
        coordinator.configure(content: content, in: scrollView, forceReset: deactivated)
    }

    private func addGestures(to scrollView: UIScrollView, coordinator: Coordinator) {
        guard onTap != nil else { return }
        let tapRecognizer = UITapGestureRecognizer(
            target: coordinator,
            action: #selector(Coordinator.handleTap)
        )
        scrollView.addGestureRecognizer(tapRecognizer)
        if doubleTapZooms {
            let doubleTapRecognizer = UITapGestureRecognizer(
                target: coordinator,
                action: #selector(Coordinator.handleDoubleTap(_:))
            )
            doubleTapRecognizer.numberOfTapsRequired = 2
            scrollView.addGestureRecognizer(doubleTapRecognizer)
            tapRecognizer.require(toFail: doubleTapRecognizer)
        }
        if livePhoto != nil {
            let holdRecognizer = UILongPressGestureRecognizer(
                target: coordinator,
                action: #selector(Coordinator.handleHold(_:))
            )
            holdRecognizer.minimumPressDuration = 0.25
            tapRecognizer.require(toFail: holdRecognizer)
            scrollView.addGestureRecognizer(holdRecognizer)
        }
    }

    static func dismantleUIView(_ scrollView: UIScrollView, coordinator: Coordinator) {
        coordinator.controls.release(scrollView)
    }

    private class ZoomScrollView: UIScrollView {
        var onLayout: ((UIScrollView) -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?(self)
        }
    }

    /// Pinches and pans on touches that the SwiftUI screen around it also follows. The system's own
    /// pans and pinches, such as the one that closes a cover, still take turns with it.
    private final class TouchSharingZoomScrollView: ZoomScrollView, UIGestureRecognizerDelegate {
        func gestureRecognizer(
            _: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            other.view !== self && !(other is UIPanGestureRecognizer) && !(other is UIPinchGestureRecognizer)
        }
    }
}

extension PaeoniaZoomableMediaView {
    final class Coordinator: NSObject, UIScrollViewDelegate {
        /// A `UIImageView` for a photo, a player layer for a video.
        let contentView: UIView
        var onZoomStateChanged: (Bool) -> Void
        var onPinchChanged: (Bool) -> Void
        var onTap: (() -> Void)?
        var isActive = true
        var fills = false
        let controls: PaeoniaImageZoomController
        private let livePhoto: PaeoniaLivePhotoPlayback?

        private let minimumZoomEpsilon: CGFloat = 0.01
        private let minimumZoomSnapThreshold: CGFloat = 0.06
        private var currentContentIdentifier: ObjectIdentifier?
        private var lastBoundsSize: CGSize = .zero
        private var fittedContentSize: CGSize = .zero
        private var reportedIsZoomed = false
        private var isResettingZoom = false
        private var pendingContent: PaeoniaZoomableContent?

        init(
            content: PaeoniaZoomableContent,
            livePhoto: PaeoniaLivePhotoPlayback?,
            cornerRadius: CGFloat,
            controls: PaeoniaImageZoomController,
            onZoomStateChanged: @escaping (Bool) -> Void,
            onPinchChanged: @escaping (Bool) -> Void,
            onTap: (() -> Void)?
        ) {
            switch content {
            case .image: contentView = UIImageView()
            case .video: contentView = StoryPlayerLayerView.PlayerView()
            }
            contentView.layer.cornerRadius = cornerRadius
            contentView.layer.cornerCurve = .continuous
            contentView.accessibilityIgnoresInvertColors = true
            if let livePhoto {
                livePhoto.view.frame = contentView.bounds
                contentView.addSubview(livePhoto.view)
            }
            self.livePhoto = livePhoto
            self.controls = controls
            self.onZoomStateChanged = onZoomStateChanged
            self.onPinchChanged = onPinchChanged
            self.onTap = onTap
        }

        func viewForZooming(in _: UIScrollView) -> UIView? {
            contentView
        }

        @objc
        func handleTap() {
            onTap?()
        }

        @objc
        func handleHold(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began: livePhoto?.hold(true)
            case .ended, .cancelled, .failed: livePhoto?.hold(false)
            default: break
            }
        }

        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with _: UIView?) {
            // A zoom the app runs itself, as back to the fitted size, has no fingers on it.
            guard let pinch = scrollView.pinchGestureRecognizer, pinch.numberOfTouches > 1 else { return }
            onPinchChanged(true)
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            if isActive { controls.bind(scrollView, coordinator: self) }
            let isZoomed = isZoomed(scrollView)
            scrollView.isScrollEnabled = isZoomed
            scrollView.panGestureRecognizer.isEnabled = isZoomed
            centerContent(in: scrollView)
            guard !isResettingZoom else { return }
            setZoomState(isZoomed)
        }

        func scrollViewDidEndZooming(
            _ scrollView: UIScrollView,
            with _: UIView?,
            atScale scale: CGFloat
        ) {
            onPinchChanged(false)
            if scale <= scrollView.minimumZoomScale + minimumZoomSnapThreshold {
                resetZoom(in: scrollView)
                return
            }

            let isZoomed = scale > scrollView.minimumZoomScale + minimumZoomEpsilon
            scrollView.isScrollEnabled = isZoomed
            scrollView.panGestureRecognizer.isEnabled = isZoomed
            centerContent(in: scrollView)
            setZoomState(isZoomed)
        }

        @objc
        func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scrollView = recognizer.view as? UIScrollView else { return }
            let animated = !UIAccessibility.isReduceMotionEnabled

            if isZoomed(scrollView) {
                resetZoom(in: scrollView, animated: animated)
                return
            }

            let zoomScale = min(scrollView.maximumZoomScale, 2)
            let zoomRect = zoomRect(
                around: recognizer.location(in: contentView),
                scale: zoomScale,
                in: scrollView
            )
            scrollView.zoom(to: zoomRect, animated: animated)
            scrollView.isScrollEnabled = true
            scrollView.panGestureRecognizer.isEnabled = true
            setZoomState(true)
        }

        func configure(content: PaeoniaZoomableContent, in scrollView: UIScrollView, forceReset: Bool) {
            defer {
                if isActive { controls.bind(scrollView, coordinator: self) }
                else { controls.release(scrollView) }
            }
            pendingContent = content
            let contentIdentifier = content.identity
            let boundsSize = scrollView.bounds.size

            guard boundsSize.width > 0, boundsSize.height > 0 else {
                show(content)
                return
            }

            let contentChanged = contentIdentifier != currentContentIdentifier
            let boundsChanged = boundsSize != lastBoundsSize

            guard contentChanged || boundsChanged || forceReset else {
                centerContent(in: scrollView)
                return
            }

            currentContentIdentifier = contentIdentifier
            lastBoundsSize = boundsSize
            show(content)
            fittedContentSize = fills ? boundsSize : Self.fittedSize(for: content.size, in: boundsSize)

            if contentChanged || forceReset || !isZoomed(scrollView) {
                resetZoom(in: scrollView)
                return
            }

            contentView.frame = CGRect(origin: .zero, size: fittedContentSize)
            scrollView.contentSize = fittedContentSize
            centerContent(in: scrollView)
        }

        private func show(_ content: PaeoniaZoomableContent) {
            contentView.clipsToBounds = fills || contentView.layer.cornerRadius > 0
            switch content {
            case let .image(image):
                contentView.contentMode = fills ? .scaleAspectFill : .scaleToFill
                (contentView as? UIImageView)?.image = image
            case let .video(player, _):
                guard let playerLayer = (contentView as? StoryPlayerLayerView.PlayerView)?.playerLayer else { return }
                playerLayer.videoGravity = fills ? .resizeAspectFill : .resizeAspect
                if playerLayer.player !== player { playerLayer.player = player }
            }
        }

        func layoutIfNeeded(in scrollView: UIScrollView) {
            guard let pendingContent else { return }
            configure(content: pendingContent, in: scrollView, forceReset: false)
        }

        /// Returns to the fitted size. With `animated`, the zoom eases out and the
        /// scroll view delegate callbacks finish the reset once the scale reaches 1.
        func resetZoom(in scrollView: UIScrollView, animated: Bool = false) {
            guard fittedContentSize.width > 0, fittedContentSize.height > 0 else { return }

            if animated, isZoomed(scrollView) {
                scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
                return
            }

            isResettingZoom = true
            defer { isResettingZoom = false }

            scrollView.contentInset = .zero
            scrollView.contentOffset = .zero
            scrollView.minimumZoomScale = 1
            scrollView.maximumZoomScale = 4
            scrollView.zoomScale = scrollView.minimumZoomScale
            contentView.transform = .identity
            contentView.frame = CGRect(origin: .zero, size: fittedContentSize)
            scrollView.contentSize = fittedContentSize
            centerContent(in: scrollView)
            scrollView.isScrollEnabled = false
            scrollView.panGestureRecognizer.isEnabled = false
            setZoomState(false)
            if isActive { controls.bind(scrollView, coordinator: self) }
        }

        func zoom(to requestedScale: CGFloat, in scrollView: UIScrollView) {
            let scale = min(scrollView.maximumZoomScale, max(scrollView.minimumZoomScale, requestedScale))
            if scale <= scrollView.minimumZoomScale + minimumZoomEpsilon {
                resetZoom(in: scrollView, animated: !UIAccessibility.isReduceMotionEnabled)
                return
            }
            let center = contentView.convert(
                CGPoint(x: scrollView.bounds.midX, y: scrollView.bounds.midY), from: scrollView
            )
            scrollView.zoom(
                to: zoomRect(around: center, scale: scale, in: scrollView),
                animated: !UIAccessibility.isReduceMotionEnabled
            )
        }

        /// A zoom target centered on `point` (in content view coordinates) that stays
        /// inside the displayed picture, so a tap in the empty bars around a photo
        /// still zooms into the photo.
        private func zoomRect(around point: CGPoint, scale: CGFloat, in scrollView: UIScrollView) -> CGRect {
            let contentBounds = contentView.bounds
            let size = CGSize(
                width: scrollView.bounds.width / scale,
                height: scrollView.bounds.height / scale
            )
            return CGRect(
                x: Self.clampedOrigin(point.x - size.width / 2, length: size.width, limit: contentBounds.width),
                y: Self.clampedOrigin(point.y - size.height / 2, length: size.height, limit: contentBounds.height),
                width: size.width,
                height: size.height
            )
        }

        private static func clampedOrigin(_ origin: CGFloat, length: CGFloat, limit: CGFloat) -> CGFloat {
            guard length < limit else { return (limit - length) / 2 }
            return min(max(origin, 0), limit - length)
        }

        private func centerContent(in scrollView: UIScrollView) {
            let horizontalInset = max((scrollView.bounds.width - scrollView.contentSize.width) / 2, 0)
            let verticalInset = max((scrollView.bounds.height - scrollView.contentSize.height) / 2, 0)
            contentView.center = CGPoint(
                x: scrollView.contentSize.width / 2 + horizontalInset,
                y: scrollView.contentSize.height / 2 + verticalInset
            )
        }

        private func isZoomed(_ scrollView: UIScrollView) -> Bool {
            scrollView.zoomScale > scrollView.minimumZoomScale + minimumZoomEpsilon
        }

        private func setZoomState(_ isZoomed: Bool) {
            guard reportedIsZoomed != isZoomed else { return }
            reportedIsZoomed = isZoomed
            onZoomStateChanged(isZoomed)
        }

        private static func fittedSize(for contentSize: CGSize, in boundsSize: CGSize) -> CGSize {
            guard contentSize.width > 0, contentSize.height > 0,
                  boundsSize.width > 0, boundsSize.height > 0
            else {
                return boundsSize
            }

            let scale = min(boundsSize.width / contentSize.width, boundsSize.height / contentSize.height)
            return CGSize(width: contentSize.width * scale, height: contentSize.height * scale)
        }
    }
}
