import AVFoundation
import CoreImage
import CoreMedia
import Synchronization
import UIKit
@preconcurrency import LiveKitWebRTC

/// One side's video. WebRTC hands it frames on its own thread, and it shows each frame in every
/// view made from it that is in a window. The views draw with `AVSampleBufferDisplayLayer`, which
/// keeps drawing in the background, so the same frames can feed system Picture in Picture.
nonisolated final class CallVideoFeed: NSObject, LKRTCVideoRenderer, @unchecked Sendable {
    /// The last few seconds, for a photo that moves. Nil for a feed no one photographs.
    let history: CallFrameHistory?

    /// Only touched on WebRTC's render thread.
    private var pool: CVPixelBufferPool?
    private var poolSize: (width: Int, height: Int) = (0, 0)
    private var poolFormat: OSType = 0

    @MainActor private var views: [WeakVideoView] = []
    @MainActor private var isMirrored = false {
        didSet {
            for view in liveViews { view.isMirrored = isMirrored }
        }
    }
    /// A camera is starting, so frames from the one before it wait out the switch instead of
    /// showing with the new camera's mirroring.
    @MainActor private var isWaitingForCamera = false
    /// The first frame after `newRun`, such as of a camera that starts again, which `onRunFrame` hears.
    @MainActor var onRunFrame: (() -> Void)?
    @MainActor private var awaitsRunFrame = false

    /// Each new `frameSize`, such as for Picture in Picture's window.
    @MainActor var onFrameSize: ((CGSize) -> Void)?
    /// Runs once, when the next frame shows.
    @MainActor var onNextFrame: (() -> Void)?
    /// The upright size of the latest frame, or zero before one comes.
    @MainActor private(set) var frameSize: CGSize = .zero
    /// The newest frame, which a view shows at once as it enters a window. Without it a view made while
    /// frames stand still, such as for a paused camera after the call shrank to its bubble, stayed black.
    @MainActor private var latest: LatestFrame?

    /// Feeds that follow this one's frames (`waitsForLead`), such as this phone's own cameras, which follow the
    /// partner's video.
    @MainActor var followers: [CallVideoFeed] = []
    /// Each frame waits for the next frame of a feed this one follows and shows with it, so the screen composites
    /// once for both. The person's own preview at 24 fps, out of phase with the partner's video at 24, made it
    /// composite about 54 times a second (Instruments on two iPhones in a video call). A newer frame replaces one
    /// that waits. Frames wait only while the leads show a frame at least every `leadGap`, so a slow, stalled or
    /// absent partner video never makes the preview choppy.
    @MainActor var waitsForLead = false {
        didSet { if !waitsForLead { showWaitingFrame() } }
    }
    @MainActor private var lastLeadFrame = -TimeInterval.infinity
    @MainActor private var leadInterval = TimeInterval.infinity
    /// `latest` waits for the lead, and the views still show the frame before it.
    @MainActor private var latestWaits = false
    private static let leadGap: TimeInterval = 0.06

    private struct LatestFrame {
        let sample: CallVideoSample
        let rotation: LKRTCVideoRotation
        let size: CGSize
        /// The degrees of `rotation` that `addedRotation` gave it.
        let added: Int

        /// The same frame with `degrees` added to the turn it came with, in place of `added`.
        func adding(_ degrees: Int) -> LatestFrame {
            guard degrees != added else { return self }
            let isQuarterTurn = (degrees - added) % 180 != 0
            return LatestFrame(
                sample: sample, rotation: CallVideoFeed.turned(rotation, by: degrees - added),
                size: isQuarterTurn ? CGSize(width: size.height, height: size.width) : size, added: degrees)
        }
    }

    /// Degrees every frame turns past the turn it comes with, such as the partner's shared screen this person
    /// turned (`CallSharedScreenTurn`). Read on WebRTC's render thread.
    private let addedRotation = Atomic(0)

    /// True when frames stop for longer than `CallFrameGaps` allows, false when they come again.
    /// Reported only while `watchForStalls(true)` is on.
    @MainActor var onStallChange: ((Bool) -> Void)?
    @MainActor private var gaps = CallFrameGaps()
    @MainActor private var isStalled = false
    @MainActor private var stallWatch: Task<Void, Never>?

    init(historySide: Int? = nil) {
        history = historySide.map(CallFrameHistory.init(longerSide:))
    }

    /// A frame has come since the feed last forgot its frames.
    @MainActor var hasFrame: Bool { latest != nil }

    /// True while the views show the frames mirrored, as for a front camera.
    @MainActor var showsMirrored: Bool { isMirrored }

    /// Where `point` in a view of `size` lands in the newest frame, from (0, 0) at the top left of
    /// the frame before it is turned upright to (1, 1). Nil before a frame comes.
    @MainActor
    func framePoint(at point: CGPoint, in size: CGSize) -> CGPoint? {
        guard let latest else { return nil }
        return Self.framePoint(
            at: point, in: size, upright: frameSize, rotation: latest.rotation, isMirrored: isMirrored)
    }

    /// The view fills its bounds with the upright frame and mirrors it after the turn
    /// (`CallVideoLayerView`), so the point goes back through each step.
    static func framePoint(
        at point: CGPoint, in size: CGSize, upright frame: CGSize, rotation: LKRTCVideoRotation, isMirrored: Bool
    ) -> CGPoint? {
        guard size.width > 0, size.height > 0, frame.width > 0, frame.height > 0 else { return nil }
        let x = isMirrored ? size.width - point.x : point.x
        let scale = max(size.width / frame.width, size.height / frame.height)
        let upright = CGPoint(
            x: ((x - size.width / 2) / scale + frame.width / 2) / frame.width,
            y: ((point.y - size.height / 2) / scale + frame.height / 2) / frame.height
        )
        // `rotation` turns the frame clockwise to stand it upright.
        let unturned = switch rotation {
        case ._90: CGPoint(x: upright.y, y: 1 - upright.x)
        case ._180: CGPoint(x: 1 - upright.x, y: 1 - upright.y)
        case ._270: CGPoint(x: 1 - upright.y, y: upright.x)
        default: upright
        }
        return CGPoint(x: min(max(unturned.x, 0), 1), y: min(max(unturned.y, 0), 1))
    }

    @MainActor
    func makeView() -> CallVideoLayerView {
        let view = CallVideoLayerView()
        view.isMirrored = isMirrored
        view.feed = self
        views.removeAll { $0.view == nil }
        views.append(WeakVideoView(view: view))
        return view
    }

    /// A view that enters a window took no frames outside it, so it shows the newest at once.
    @MainActor
    fileprivate func showLatestFrame(in view: CallVideoLayerView) {
        guard let latest else { return }
        view.enqueue(latest.sample, rotation: latest.rotation)
    }

    /// The newest frame upright and mirrored the way the views show it, for a photo of the call.
    @MainActor
    func snapshot() -> CGImage? {
        guard let latest, case let .pixelBuffer(buffer) = latest.sample.content else { return nil }
        let orientation = Self.orientation(of: latest.rotation)
        let isMirrored = isMirrored
        return buffer.withUnsafeBuffer { pixelBuffer in
            var image = CIImage(cvPixelBuffer: pixelBuffer).oriented(orientation)
            if isMirrored {
                image = image.oriented(.upMirrored)
            }
            return Self.photoContext.createCGImage(image, from: image.extent)
        }
    }

    @MainActor private static let photoContext = CIContext()

    static func orientation(of rotation: LKRTCVideoRotation) -> CGImagePropertyOrientation {
        switch rotation {
        case ._90: .right
        case ._180: .down
        case ._270: .left
        default: .up
        }
    }

    /// Turns every frame `rotation` past the turn it comes with, the one on screen at once, so the views, the
    /// frame's size, photos and their clips all follow.
    @MainActor
    func turnFrames(by rotation: LKRTCVideoRotation) {
        guard addedRotation.exchange(rotation.rawValue, ordering: .relaxed) != rotation.rawValue,
              let latest
        else { return }
        display(latest.adding(rotation.rawValue))
    }

    /// `rotation` turned `degrees` further clockwise.
    private static func turned(_ rotation: LKRTCVideoRotation, by degrees: Int) -> LKRTCVideoRotation {
        LKRTCVideoRotation(rawValue: ((rotation.rawValue + degrees) % 360 + 360) % 360) ?? rotation
    }

    /// Empties every view and takes back any turn, such as when a call ends.
    @MainActor
    func clear() {
        addedRotation.store(0, ordering: .relaxed)
        awaitsRunFrame = false
        watchForStalls(false)
        forgetLatestFrame()
    }

    /// Empties every view and forgets the newest frame, so a camera that turns on again later does
    /// not first show a picture from before. `keepingViews` forgets the frames only for photos.
    @MainActor
    func forgetLatestFrame(keepingViews: Bool = false) {
        if !keepingViews { for view in liveViews { view.flush() } }
        frameSize = .zero
        latest = nil
        history?.clear()
    }

    /// Watches for frames that stop coming, such as while the partner's camera is on. Each start
    /// waits for a first frame, so a camera that is still starting does not count as stalled.
    @MainActor
    func watchForStalls(_ isOn: Bool) {
        guard isOn != (stallWatch != nil) else { return }
        stallWatch?.cancel()
        stallWatch = nil
        gaps = CallFrameGaps()
        setStalled(false)
        guard isOn else { return }
        stallWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                setStalled(gaps.isStalled(at: ProcessInfo.processInfo.systemUptime))
            }
        }
    }

    @MainActor
    private func setStalled(_ stalled: Bool) {
        guard stalled != isStalled else { return }
        isStalled = stalled
        onStallChange?(stalled)
    }

    @MainActor private var liveViews: [CallVideoLayerView] {
        views.compactMap(\.view)
    }

    func setSize(_ size: CGSize) {}

    func renderFrame(_ frame: LKRTCVideoFrame?) {
        guard let frame, let sample = sampleBuffer(for: frame) else { return }
        let added = addedRotation.load(ordering: .relaxed)
        let rotation = Self.turned(frame.rotation, by: added)
        if let history, case let .pixelBuffer(buffer) = sample.content {
            buffer.withUnsafeBuffer { history.add($0, rotation: rotation, at: ProcessInfo.processInfo.systemUptime) }
        }
        let isQuarterTurn = rotation == ._90 || rotation == ._270
        let size = isQuarterTurn
            ? CGSize(width: Int(frame.height), height: Int(frame.width))
            : CGSize(width: Int(frame.width), height: Int(frame.height))
        let next = LatestFrame(sample: sample, rotation: rotation, size: size, added: added)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.show(next)
            }
        }
    }

    /// The lane's camera turned on, so its next frame is the first of a new run (`onRunFrame`). A frame
    /// that comes while it is off, such as a late one of the run that stopped, is none.
    @MainActor
    func newRun() {
        awaitsRunFrame = true
    }

    /// Holds the picture still while the camera switches.
    @MainActor
    func cameraWillStart() {
        isWaitingForCamera = true
    }

    /// The new camera sends now. A front camera shows mirrored, like a mirror.
    @MainActor
    func cameraStarted(isMirrored: Bool) {
        self.isMirrored = isMirrored
        isWaitingForCamera = false
    }

    @MainActor
    private func show(_ frame: LatestFrame) {
        guard !isWaitingForCamera else { return }
        if stallWatch != nil {
            gaps.frameArrived(at: ProcessInfo.processInfo.systemUptime)
            setStalled(false)
        }
        // A turn can change between the render thread and here.
        display(frame.adding(addedRotation.load(ordering: .relaxed)))
        if awaitsRunFrame {
            awaitsRunFrame = false
            onRunFrame?()
        }
        if let onNextFrame {
            self.onNextFrame = nil
            onNextFrame()
        }
    }

    @MainActor
    private func display(_ frame: LatestFrame) {
        if frame.size != frameSize {
            frameSize = frame.size
            onFrameSize?(frame.size)
        }
        latest = frame
        latestWaits = waitsForLead && leadInterval < Self.leadGap
            && ProcessInfo.processInfo.systemUptime - lastLeadFrame < Self.leadGap
        if !latestWaits {
            showLatest()
        }
    }

    @MainActor
    private func showLatest() {
        guard let latest else { return }
        // Every frame a view takes crosses to mediaplaybackd, so a view outside a window, such as Picture in
        // Picture's while it is closed, takes none until it enters one (`CallVideoLayerView.didMoveToWindow`).
        for view in liveViews where view.window != nil {
            view.enqueue(latest.sample, rotation: latest.rotation)
        }
        let now = ProcessInfo.processInfo.systemUptime
        for follower in followers {
            follower.leadInterval = now - follower.lastLeadFrame
            follower.lastLeadFrame = now
            follower.showWaitingFrame()
        }
    }

    @MainActor
    private func showWaitingFrame() {
        guard latestWaits else { return }
        latestWaits = false
        showLatest()
    }

    private func sampleBuffer(for frame: LKRTCVideoFrame) -> CallVideoSample? {
        guard let pixelBuffer = pixelBuffer(for: frame) else { return nil }
        var sample = CMReadySampleBuffer(
            pixelBuffer: CVReadOnlyPixelBuffer(unsafeBuffer: pixelBuffer),
            presentationTimeStamp: CMTime(value: frame.timeStampNs, timescale: 1_000_000_000)
        )
        // The renderer's synchronizer never runs, so each frame shows as soon as it arrives.
        sample.sampleAttachments.displayImmediately = true
        return CallVideoSample(sample)
    }

    private func pixelBuffer(for frame: LKRTCVideoFrame) -> CVPixelBuffer? {
        if let buffer = frame.buffer as? LKRTCCVPixelBuffer {
            return buffer.requiresCropping() ? cropped(buffer) : buffer.pixelBuffer
        }
        // Software decoders (VP8, VP9, AV1) give planar I420 frames. The display layer takes NV12.
        return nv12Buffer(from: frame.buffer.toI420())
    }

    /// The part of the buffer the frame is, such as where WebRTC's adapter scaled or cut the camera's
    /// capture to the size it sends.
    private func cropped(_ buffer: LKRTCCVPixelBuffer) -> CVPixelBuffer? {
        let format = CVPixelBufferGetPixelFormatType(buffer.pixelBuffer)
        guard let output = pooledBuffer(width: Int(buffer.cropWidth), height: Int(buffer.cropHeight), format: format),
              buffer.cropAndScale(to: output, withTempBuffer: nil)
        else { return nil }
        return output
    }

    private func nv12Buffer(from source: any LKRTCI420BufferProtocol) -> CVPixelBuffer? {
        let width = Int(source.width)
        let height = Int(source.height)
        guard let output = pooledBuffer(
            width: width, height: height, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        else { return nil }
        CVPixelBufferLockBaseAddress(output, [])
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let lumaBase = CVPixelBufferGetBaseAddressOfPlane(output, 0),
              let chromaBase = CVPixelBufferGetBaseAddressOfPlane(output, 1)
        else {
            return nil
        }
        let luma = lumaBase.assumingMemoryBound(to: UInt8.self)
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(output, 0)
        for row in 0..<height {
            (luma + row * lumaStride).update(from: source.dataY + row * Int(source.strideY), count: width)
        }
        let chroma = chromaBase.assumingMemoryBound(to: UInt8.self)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(output, 1)
        for row in 0..<Int(source.chromaHeight) {
            let line = chroma + row * chromaStride
            let blue = source.dataU + row * Int(source.strideU)
            let red = source.dataV + row * Int(source.strideV)
            for column in 0..<Int(source.chromaWidth) {
                line[column * 2] = blue[column]
                line[column * 2 + 1] = red[column]
            }
        }
        return output
    }

    private func pooledBuffer(width: Int, height: Int, format: OSType) -> CVPixelBuffer? {
        guard let pool = pool(width: width, height: height, format: format) else { return nil }
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess else { return nil }
        return output
    }

    private func pool(width: Int, height: Int, format: OSType) -> CVPixelBufferPool? {
        if let pool, poolSize == (width, height), poolFormat == format {
            return pool
        }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: format,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var created: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created)
        pool = created
        poolSize = (width, height)
        poolFormat = format
        return created
    }

    private struct WeakVideoView {
        weak var view: CallVideoLayerView?
    }
}

typealias CallVideoSample = CMReadySampleBuffer<CMSampleBuffer.DynamicContent>

/// Shows one side's video, filled to its bounds and turned the way the sender held the phone. Cameras send
/// whole frames, so a tile that changes shape only moves its edges over a picture that stays filled.
final class CallVideoLayerView: UIView, CallWindowWatching {
    /// Called when the view enters or leaves a window, so Picture in Picture can follow the
    /// partner's video on screen.
    var onWindowChange: (() -> Void)?
    var isMirrored = false {
        didSet { setNeedsLayout() }
    }
    /// The feed that made it, which hands it the newest frame as it enters a window.
    fileprivate weak var feed: CallVideoFeed?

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
        if isMirrored {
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
