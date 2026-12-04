import AVFoundation
import CoreMedia
import UIKit
@preconcurrency import LiveKitWebRTC

/// Shows one side's video, filled to its bounds and turned the way the sender held the phone. Cameras send
/// whole frames, so a tile that changes shape only moves its edges over a picture that stays filled.
final class CallVideoLayerView: UIView, CallWindowWatching {
    /// Called when the view enters or leaves a window, so Picture in Picture can follow the
    /// partner's video on screen.
    var onWindowChange: (() -> Void)?
    var isMirrored = false {
        didSet { setNeedsLayout() }
    }
    var allowsMirroring = true {
        didSet { if allowsMirroring != oldValue { setNeedsLayout() } }
    }
    /// The feed that made it, which hands it the newest frame as it enters a window.
    weak var feed: CallVideoFeed?

    private let displayLayer: CallDisplayLayer
    /// The display layer's renderer takes frames only through a synchronizer's receiver.
    private let synchronizer: AVSampleBufferRenderSynchronizer
    private let receiver: AVSampleBufferVideoRenderer.Receiver
    private var rotation: LKRTCVideoRotation = ._0

    override init(frame: CGRect) {
        let displayLayer = CallDisplayLayer()
        let synchronizer = AVSampleBufferRenderSynchronizer()
        receiver = synchronizer.sampleBufferReceiver(adding: displayLayer.sampleBufferRenderer)
        self.displayLayer = displayLayer
        self.synchronizer = synchronizer
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        isUserInteractionEnabled = false
        displayLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(displayLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            feed?.showLatestFrame(in: self)
        }
        onWindowChange?()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let isQuarterTurn = rotation == ._90 || rotation == ._270
        displayLayer.bounds = CGRect(
            origin: .zero,
            size: isQuarterTurn ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
        )
        displayLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        var transform = CATransform3DMakeRotation(CGFloat(rotation.rawValue) * .pi / 180, 0, 0, 1)
        if isMirrored && allowsMirroring {
            transform = CATransform3DConcat(transform, CATransform3DMakeScale(-1, 1, 1))
        }
        displayLayer.transform = transform
        CATransaction.commit()
    }

    func enqueue(_ sample: CallVideoSample, rotation: LKRTCVideoRotation) {
        if rotation != self.rotation {
            self.rotation = rotation
            setNeedsLayout()
        }
        switch receiver.enqueueImmediately(sample) {
        case .cancelledDueToFlushRequiredToResume, .cancelledDueToError:
            // The renderer stops after the app was in the background. A flush starts it again.
            receiver.flush()
            _ = receiver.enqueueImmediately(sample)
        default:
            break
        }
    }

    func flush() {
        Task { await receiver.flush(removingDisplayedImage: true) }
    }
}

/// Places its picture at once. At a first frame or a frame of another size the display layer lays out its
/// content with a 0.25 s animation of its own, which ignores disabled actions and starts from the picture
/// unscaled at the top left corner, so the picture glided in from there (a probe of the layer tree,
/// 2026-12-02).
private nonisolated final class CallDisplayLayer: AVSampleBufferDisplayLayer {
    override func layoutSublayers() {
        super.layoutSublayers()
        for content in sublayers ?? [] {
            content.removeAllAnimations()
        }
    }
}
