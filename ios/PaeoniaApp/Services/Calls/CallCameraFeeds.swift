import UIKit

/// One side's camera video: a feed for each camera lane, which notes the lane's frame size, stalls
/// and last seconds, and the main lane, which every view made here shows.
final class CallCameraFeeds {
    let lanes = CallByLane { _ in CallVideoFeed(historySide: CallMotion.longerSide) }
    private(set) var mainLane = CallCameraLane.first
    private var views: [WeakView] = []

    var main: CallVideoFeed {
        lanes[mainLane]
    }

    func makeView() -> CallLaneVideoView {
        let view = CallLaneVideoView()
        view.show(main)
        views.removeAll { $0.view == nil }
        views.append(WeakView(view: view))
        return view
    }

    func setMainLane(_ lane: CallCameraLane) {
        forgetNextMainLane()
        show(lane)
    }

    /// Makes `lane` main once its feed shows a frame that comes after this, so a lane that is still
    /// starting shows no black and a lane shown before no frame from then. Until then the main lane
    /// stays. `onShown` runs once `lane` is main.
    func setMainLaneAtItsNextFrame(_ lane: CallCameraLane, onShown: @escaping () -> Void) {
        forgetNextMainLane()
        guard lane != mainLane else { return }
        lanes[lane].onNextFrame = { [weak self] in
            self?.show(lane)
            onShown()
        }
    }

    /// Runs `action` once `lane`'s feed shows a frame that comes after this, so what waits for the lane
    /// has a picture to show. The frame it showed before is forgotten.
    func afterNextFrame(of lane: CallCameraLane, _ action: @escaping () -> Void) {
        lanes[lane].forgetLatestFrame()
        lanes[lane].onNextFrame = action
    }

    private func forgetNextMainLane() {
        for lane in CallCameraLane.allCases {
            lanes[lane].onNextFrame = nil
        }
    }

    private func show(_ lane: CallCameraLane) {
        guard lane != mainLane else { return }
        mainLane = lane
        for view in views.compactMap(\.view) {
            view.show(main)
        }
    }

    /// Empties every view, such as when a call ends.
    func clear() {
        for lane in CallCameraLane.allCases {
            lanes[lane].clear()
        }
        setMainLane(.first)
    }

    private struct WeakView {
        weak var view: CallLaneVideoView?
    }
}

/// A view that shows one lane's feed at a time (`CallCameraFeeds`).
final class CallLaneVideoView: UIView, CallWindowWatching {
    var onWindowChange: (() -> Void)?
    private var shown: CallVideoLayerView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ feed: CallVideoFeed) {
        shown?.removeFromSuperview()
        let view = feed.makeView()
        view.frame = bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(view)
        shown = view
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?()
    }
}

/// A view Picture in Picture follows on and off the screen.
protocol CallWindowWatching: UIView {
    var onWindowChange: (() -> Void)? { get set }
}
