import AVFoundation
import CoreImage
import CoreMedia
import UIKit
@preconcurrency import LiveKitWebRTC

/// One side's video. WebRTC hands it frames on its own thread, and it shows each frame in every
/// view made from it. The views draw with `AVSampleBufferDisplayLayer`, which keeps drawing in the
/// background, so the same frames can feed system Picture in Picture.
nonisolated final class CallVideoFeed: NSObject, LKRTCVideoRenderer, @unchecked Sendable {
    /// The last few seconds, for a photo that moves. Nil for a feed no one photographs.
    let history: CallFrameHistory?

    /// Only touched on WebRTC's render thread.
    private var pool: CVPixelBufferPool?
    private var poolSize: (width: Int, height: Int) = (0, 0)
    private var poolFormat: OSType = 0

    @MainActor private var views: [WeakVideoView] = []
    /// The crop the sender cut the pictures on screen to (`CallCameraPlan.crops`, `CallCameraSending.crops`), so
    /// the views show each whole instead of filling their tile. A change of crop shows with the first frame of
    /// the new shape (`CallCropFollow`), and `onCropShown` says when the pictures turn cut or uncut.
    @MainActor private var cropFollow = CallCropFollow()
    @MainActor var onCropShown: ((Bool) -> Void)?
    @MainActor private var cropWait: Task<Void, Never>?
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
    /// The strip this screen asks the partner to cut to, for one of their lanes (`CallEarlyCut`).
    @MainActor var strip: CGFloat?
    /// The stage lays this partner lane out in the strip (`CallSession.laysOutInStrip`), so frames cut to it
    /// fit as they come once its slide is over (`CallEarlyCut`).
    @MainActor var isInStrip = false {
        didSet {
            guard isInStrip != oldValue else { return }
            earlyCut.layOut(inStrip: isInStrip, at: ProcessInfo.processInfo.systemUptime)
            waitForEarlyCut()
        }
    }
    @MainActor private var earlyCut = CallEarlyCut()
    @MainActor private var heldFrame: LatestFrame?
    @MainActor private var earlyCutDeadline: Task<Void, Never>?
    @MainActor private var awaitsRunFrame = false

    /// Each new `frameSize`, such as for Picture in Picture's window.
    @MainActor var onFrameSize: ((CGSize) -> Void)?
    /// Runs once, when the next frame shows.
    @MainActor var onNextFrame: (() -> Void)?
    /// The upright size of the latest frame, or zero before one comes.
    @MainActor private(set) var frameSize: CGSize = .zero
    /// The newest frame, which a view made later shows at once. Without it a view made while frames
    /// stand still, such as for a paused camera after the call shrank to its bubble, stayed black.
    @MainActor private var latest: LatestFrame?

    private struct LatestFrame {
        let sample: CallVideoSample
        let rotation: LKRTCVideoRotation
        let size: CGSize
        /// Width over height of the camera's whole picture as the frame stands (`CallReframe`).
        let camera: CGFloat
    }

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

    /// The sender cuts the frames to `crop`, or stops cutting them, from the frame it sends next.
    @MainActor
    func setCrop(_ crop: CallCameraCrop?) {
        guard crop != cropFollow.intended else { return }
        cropWait?.cancel()
        cropWait = nil
        if let change = cropFollow.request(crop, frameSize: frameSize) {
            cropShown(change)
            return
        }
        guard cropFollow.intended != cropFollow.shown else { return }
        cropWait = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            cropFollow.waitIsOver()
        }
    }

    /// Shows the held frame when its wait is over, in case no newer frame comes first.
    @MainActor
    private func waitForEarlyCut() {
        earlyCutDeadline?.cancel()
        guard let release = earlyCut.release else {
            earlyCutDeadline = nil
            return
        }
        earlyCutDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, release - ProcessInfo.processInfo.systemUptime)))
            guard !Task.isCancelled, let self, let frame = heldFrame else { return }
            show(frame)
        }
    }

    /// The views fill their tile even with a cut picture, such as the partner's lone camera on its way back
    /// to uncut (`CallSession.isUncutting`).
    @MainActor var fillsCutPictures = false {
        didSet {
            for view in liveViews { view.showsWhole = showsWhole }
        }
    }

    @MainActor private var showsWhole: Bool { cropFollow.shown != nil && !fillsCutPictures }

    /// The newest frame as the views show it (`CallReframe`).
    @MainActor private var shownPicture: CallReframe.Picture? {
        latest.map {
            CallReframe.Picture(
                shape: $0.size.width / $0.size.height, showsWhole: showsWhole, isCut: cropFollow.shown != nil)
        }
    }

    @MainActor
    private func cropShown(_ change: CallCropFollow.Change?) {
        guard let change else { return }
        cropWait?.cancel()
        cropWait = nil
        for view in liveViews { view.showsWhole = showsWhole }
        if (change.old != nil) != (change.new != nil) {
            onCropShown?(change.new != nil)
        }
    }

    @MainActor
    func makeView() -> CallVideoLayerView {
        let view = CallVideoLayerView()
        view.isMirrored = isMirrored
        view.showsWhole = showsWhole
        if let latest {
            view.enqueue(latest.sample, rotation: latest.rotation)
        }
        views.removeAll { $0.view == nil }
        views.append(WeakVideoView(view: view))
        return view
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

    /// Empties every view, such as when a call ends.
    @MainActor
    func clear() {
        awaitsRunFrame = false
        isInStrip = false
        cropWait?.cancel()
        cropFollow = CallCropFollow()
        watchForStalls(false)
        forgetLatestFrame()
    }

    /// Empties every view and forgets the newest frame, so a camera that turns on again later does
    /// not first show a picture from before. `keepingViews` forgets the frames only for photos.
    @MainActor
    func forgetLatestFrame(keepingViews: Bool = false) {
        if !keepingViews { for view in liveViews { view.flush() } }
        dropHeldFrame()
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
        let rotation = frame.rotation
        if let history, case let .pixelBuffer(buffer) = sample.content {
            buffer.withUnsafeBuffer { history.add($0, rotation: rotation, at: ProcessInfo.processInfo.systemUptime) }
        }
        let isQuarterTurn = rotation == ._90 || rotation == ._270
        let size = isQuarterTurn
            ? CGSize(width: Int(frame.height), height: Int(frame.width))
            : CGSize(width: Int(frame.width), height: Int(frame.height))
        let camera = Self.cameraShape(of: frame, quarterTurn: isQuarterTurn)
        let next = LatestFrame(sample: sample, rotation: rotation, size: size, camera: camera)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.show(next)
            }
        }
    }

    /// This phone's own frames are a window of the camera's buffer (`CallCameraCrop.crop`), so the buffer gives
    /// the camera's whole picture. The partner's come cut, so theirs is the 16:9 the capture picks
    /// (`CallCameras.format`), tall while the frame stands turned.
    private static func cameraShape(of frame: LKRTCVideoFrame, quarterTurn: Bool) -> CGFloat {
        let whole = (frame.buffer as? LKRTCCVPixelBuffer).flatMap { $0.requiresCropping() ? $0.pixelBuffer : nil }
        let shape = whole.map { CGFloat(CVPixelBufferGetWidth($0)) / CGFloat(CVPixelBufferGetHeight($0)) } ?? 16 / 9
        return quarterTurn ? 1 / shape : shape
    }

    /// The lane's camera turned on, so its next frame is the first of a new run (`onRunFrame`). A frame
    /// that comes while it is off, such as a late one of the run that stopped, is none.
    @MainActor
    func newRun() {
        awaitsRunFrame = true
        dropHeldFrame()
    }

    /// A frame held from before a new run or a forget would show a stale picture and count as the run's first.
    @MainActor
    private func dropHeldFrame() {
        earlyCut.forget()
        heldFrame = nil
        earlyCutDeadline?.cancel()
        earlyCutDeadline = nil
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
        let now = ProcessInfo.processInfo.systemUptime
        let size = frame.size
        guard earlyCut.frame(isCut: CallEarlyCut.isCut(size, to: strip), at: now) else {
            heldFrame = frame
            waitForEarlyCut()
            return
        }
        heldFrame = nil
        earlyCutDeadline?.cancel()
        earlyCutDeadline = nil
        let before = shownPicture
        if size != frameSize {
            frameSize = size
            onFrameSize?(size)
        }
        latest = frame
        let change = cropFollow.frameShown(size: size)
        cropShown(change)
        var reframe: CallReframe?
        if change != nil, let before, let after = shownPicture {
            reframe = CallReframe(before, after, camera: frame.camera)
        }
        for view in liveViews {
            view.enqueue(frame.sample, rotation: frame.rotation, reframe: reframe)
        }
        if awaitsRunFrame {
            awaitsRunFrame = false
            onRunFrame?()
        }
        if let onNextFrame {
            self.onNextFrame = nil
            onNextFrame()
        }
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

    /// The part of the camera's frame that it sends, such as its crop's shape
    /// (`CallCameraCrop`), so the viewfinder and a photo show what the partner sees.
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

/// Shows one side's video, filled to its bounds and turned the way the sender held the phone.
final class CallVideoLayerView: UIView, CallWindowWatching {
    /// Called when the view enters or leaves a window, so Picture in Picture can follow the
    /// partner's video on screen.
    var onWindowChange: (() -> Void)?
    var isMirrored = false {
        didSet { setNeedsLayout() }
    }

    private let displayLayer: AVSampleBufferDisplayLayer
    /// The display layer's renderer takes frames only through a synchronizer's receiver.
    private let synchronizer: AVSampleBufferRenderSynchronizer
    private let receiver: AVSampleBufferVideoRenderer.Receiver
    private var rotation: LKRTCVideoRotation = ._0
    /// The picture comes from a crop (`CallVideoFeed.isCrop`), so it shows whole: while its tile
    /// changes shape around it, as when a phone turns, none of it is cut off and the rest is the stage
    /// behind it. At rest the tile matches the picture. Any other picture fills its tile.
    var showsWhole = false {
        didSet {
            displayLayer.videoGravity = showsWhole ? .resizeAspect : .resizeAspectFill
            backgroundColor = showsWhole ? .clear : .black
        }
    }

    override init(frame: CGRect) {
        let displayLayer = AVSampleBufferDisplayLayer()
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

    /// `reframe` eases a picture of another cut into place from where the one before drew (`CallReframe`).
    func enqueue(_ sample: CallVideoSample, rotation: LKRTCVideoRotation, reframe: CallReframe? = nil) {
        reframe?.play(on: layer, in: bounds.size)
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
