import AVFoundation
@preconcurrency import LiveKitWebRTC

/// The phone's cameras for a video call, one per camera lane. Frames go to each lane's video
/// source. The only code that touches LiveKit's capturers, their capture session and the camera
/// devices: callers say what to capture with `run`.
final class CallCameras {
    /// Sharp full screen on the partner's iPad. Through TURN, on a hot phone and on a weak
    /// connection, WebRTC sends it smaller (`CallVideoLimits`).
    private static let targetPixels = 1_920 * 1_080
    /// For a small capture (`CallCameraPlan.capturesSmall`).
    private static let smallPixels = 640 * 480

    static let canRunBoth = AVCaptureMultiCamSession.isMultiCamSupported && pairedBackCamera() != nil

    /// True when iOS stops the running cameras for now, such as when the app leaves the screen
    /// without Picture in Picture or another app takes the camera, and false when they send again.
    /// One capture session runs every camera, so iOS stops them together.
    var onInterruption: ((Bool) -> Void)?
    /// A lane's camera sent its first frame since it started or resumed, with what the back camera
    /// can change when it is the back one: its zoom, which starts where the person last left it,
    /// and its flashlight, which starts off. A camera counts as running only from here, because
    /// LiveKit reports a start that delivers no frames as a success.
    var onStarted: ((CallCameraLane, CallCameraLens, CallBackCamera?) -> Void)?
    /// The back camera's flashlight went on or off. iOS turns it off when the phone gets too hot,
    /// and while the camera is stopped for now.
    var onTorchChange: ((Bool) -> Void)?
    /// The effects iOS draws on a camera, read once it starts and again before it stops.
    var onEffects: ((CallCameraEffects) -> Void)?

    private struct Lane {
        var capture = CallLaneCapture.off
        var device: AVCaptureDevice?
    }

    private let sources: CallByLane<LKRTCVideoSource>
    private var lanes = CallByLane(repeating: Lane())
    private var plan = CallCapturePlan.off
    private var isInterrupted = false
    /// The back camera's zoom, which it takes again at each start, such as after the front camera.
    private var backZoom = 1.0
    private var torchObservation: NSKeyValueObservation?
    private var observers: [any NSObjectProtocol] = []

    init(sources: CallByLane<LKRTCVideoSource>) {
        self.sources = sources
        let session = CallCapturers.session
        observers = [
            (AVCaptureSession.wasInterruptedNotification, true),
            (AVCaptureSession.interruptionEndedNotification, false),
        ].map { name, isInterrupted in
            NotificationCenter.default.addObserver(forName: name, object: session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setInterrupted(isInterrupted) }
            }
        }
    }

    isolated deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Captures what `plan` says, from what runs now (`CallCaptureSteps`). Running the same plan
    /// again changes nothing.
    func run(_ plan: CallCapturePlan) {
        let previous = self.plan
        let wasCapturing = isCapturing
        self.plan = plan
        var started: Set<CallCameraLane> = []
        for step in CallCaptureSteps.steps(from: lanes.map(\.capture), to: plan, isInterrupted: isInterrupted) {
            if case let .start(lane, _) = step {
                started.insert(lane)
            }
            take(step)
        }
        for lane in CallCameraLane.allCases {
            CallCapturers.made[lane]?.frames.setCrop(plan.crops[lane])
            // A camera that just started took the rate with its start.
            if plan.maxFramesPerSecond != previous.maxFramesPerSecond, !started.contains(lane),
               let device = lanes[lane].device {
                Self.lockFrameRate(device, plan.maxFramesPerSecond)
            }
        }
        if isCapturing != wasCapturing {
            CallHoldSensor.shared.setUsed(isCapturing, by: .camera)
        }
        if !isCapturing {
            setInterrupted(false)
        }
    }

    func stop() {
        run(.off)
    }

    /// Zooms the back camera to `factor`, kept inside its range. Returns the zoom it set, or nil
    /// when the back camera is not running or would not take it.
    func setZoom(_ factor: Double) -> Double? {
        guard let applied = backCamera?.setZoom(factor) else { return nil }
        backZoom = applied
        return applied
    }

    /// Focuses and exposes `lens` at `point`, from (0, 0) at the top left of the frame it sends to
    /// (1, 1), before the frame is turned. Returns false when it can do neither or doesn't run.
    func focus(_ lens: CallCameraLens, at point: CGPoint) -> Bool {
        guard let device = runningDevice(of: lens) else { return false }
        guard let lane = plan.lanes.firstLane(where: { $0 == lens }), let crop = plan.crops[lane] else {
            return device.focus(at: point)
        }
        let size = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let window = crop.window(
            width: Int(size.width), height: Int(size.height), rotation: CallHoldSensor.hold.cameraRotation(lens))
        return device.focus(at: CGPoint(
            x: (window.minX + point.x * window.width) / CGFloat(size.width),
            y: (window.minY + point.y * window.height) / CGFloat(size.height)
        ))
    }

    /// Turns the back camera's flashlight on or off. `onTorchChange` reports it once it does.
    func setTorch(_ isOn: Bool) {
        guard let backCamera, backCamera.hasTorch, (backCamera.torchMode == .on) != isOn,
              (try? backCamera.lockForConfiguration()) != nil
        else { return }
        if isOn {
            // Throws while the phone is too hot for the flashlight.
            try? backCamera.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
        } else {
            backCamera.torchMode = .off
        }
        backCamera.unlockForConfiguration()
    }

    // MARK: Steps

    private func take(_ step: CallCaptureStep) {
        switch step {
        case let .stop(lane): stop(lane)
        case let .pause(lane): pause(lane)
        case let .start(lane, capture): start(lane, capture)
        case let .resume(lane): resume(lane)
        }
    }

    private func start(_ lane: CallCameraLane, _ capture: CallLensCapture) {
        guard let (device, format) = Self.camera(for: capture) else {
            CallStatsLog.note("camera \(capture.lens) \(capture.setup) has no device or format, so it does not start")
            return
        }
        let (capturer, frames) = CallCapturers.capturer(lane)
        lanes[lane].capture = .running(capture)
        lanes[lane].device = device
        let start = frames.bind(
            source: sources[lane], lens: capture.lens, device: device, session: capturer.captureSession
        ) { [weak self] generation in
            self?.firstFrame(lane, generation)
        }
        if capture.lens == .back, device.hasTorch {
            torchObservation = device.observe(\.isTorchActive, options: [.new]) { @Sendable [weak self] device, _ in
                let isOn = device.isTorchActive
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.onTorchChange?(isOn) }
                }
            }
        }
        capturer.startCapture(
            with: device,
            format: format,
            fps: Self.frameRate(plan.maxFramesPerSecond, in: format),
            completionHandler: { @Sendable [weak self] _ in
                frames.withRun { $0.startEnded(start) }
                frames.updateConnection()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.startEnded(lane, start) }
                }
            }
        )
    }

    private func startEnded(_ lane: CallCameraLane, _ start: Int) {
        guard CallCapturers.made[lane]?.frames.withRun({ $0.start }) == start, let device = lanes[lane].device else {
            return
        }
        // A tap before the switch left its point on the device.
        _ = device.focus(at: CGPoint(x: 0.5, y: 0.5))
        noteEffects(of: device, on: lane, isStarting: true)
    }

    private func stop(_ lane: CallCameraLane) {
        guard let device = lanes[lane].device else { return }
        if case .running = lanes[lane].capture {
            noteEffects(of: device, on: lane, isStarting: false)
        }
        if device.position == .back {
            setTorch(false)
            torchObservation = nil
        }
        lanes[lane] = Lane()
        guard let (capturer, frames) = CallCapturers.made[lane] else { return }
        frames.withRun { $0.stopped() }
        capturer.stopCapture()
    }

    private func pause(_ lane: CallCameraLane) {
        guard case let .running(capture) = lanes[lane].capture, let device = lanes[lane].device else { return }
        if device.position == .back {
            setTorch(false)
        }
        lanes[lane].capture = .paused(capture)
        guard let frames = CallCapturers.made[lane]?.frames else { return }
        frames.withRun { $0.paused() }
        frames.updateConnection()
    }

    private func resume(_ lane: CallCameraLane) {
        guard case let .paused(capture) = lanes[lane].capture, let frames = CallCapturers.made[lane]?.frames else {
            return
        }
        lanes[lane].capture = .running(capture)
        frames.withRun { $0.resumed() }
        frames.updateConnection()
    }

    private func firstFrame(_ lane: CallCameraLane, _ generation: Int) {
        guard CallCapturers.made[lane]?.frames.withRun({ $0.generation }) == generation,
              case let .running(capture) = lanes[lane].capture
        else { return }
        onStarted?(lane, capture.lens, capture.lens == .back ? startedBackCamera() : nil)
    }

    // MARK: State

    private var isCapturing: Bool {
        lanes.firstLane { $0.device != nil } != nil
    }

    /// The back camera while it runs, so the call screen can zoom it.
    private var backCamera: AVCaptureDevice? {
        runningDevice(of: .back)
    }

    private func runningDevice(of lens: CallCameraLens) -> AVCaptureDevice? {
        let lane = lanes.firstLane { lane in
            if case let .running(capture) = lane.capture { capture.lens == lens } else { false }
        }
        return lane.flatMap { lanes[$0].device }
    }

    private func setInterrupted(_ interrupted: Bool) {
        guard interrupted != isInterrupted, !interrupted || isCapturing else { return }
        isInterrupted = interrupted
        onInterruption?(interrupted)
        if !interrupted {
            // A new size waited for the cameras to run again.
            run(plan)
        }
    }

    /// After the capturer's start, which sets a zoom of its own.
    private func startedBackCamera() -> CallBackCamera? {
        guard let backCamera else { return nil }
        let state = CallBackCamera(zoom: backCamera.zoom(to: backZoom), isTorchOn: backCamera.hasTorch ? false : nil)
        return state == CallBackCamera() ? nil : state
    }

    /// Logs the effects at the start, under `CallStats`, with whether the session is the shared
    /// multi-camera one, which allows only formats that support several cameras at once.
    private func noteEffects(of device: AVCaptureDevice, on lane: CallCameraLane, isStarting: Bool) {
        let effects = CallCameraEffects(device: device)
        if isStarting {
            let format = device.activeFormat
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            CallStatsLog.note(
                "camera \(device.position == .front ? "front" : "back") \(size.width)x\(size.height)"
                    + " on the \(lane) lane"
                    + ", binned \(format.isVideoBinned), effects supported \(effects.supported.line)"
                    + ", active \(effects.active.line), multi-camera format \(format.isMultiCamSupported)"
                    + ", multi-camera session \(CallCapturers.session is AVCaptureMultiCamSession)"
            )
        }
        onEffects?(effects)
    }
}

// MARK: Devices and formats

extension CallCameras {
    private static func camera(for capture: CallLensCapture) -> (AVCaptureDevice, AVCaptureDevice.Format)? {
        switch capture.setup {
        case .alone: camera(front: capture.lens == .front, small: capture.isSmall)
        case .pair: pairedCamera(capture.lens, small: capture.isSmall)
        }
    }

    /// The front camera, or the back camera that joins the most lenses, so zooming out reaches the
    /// ultra wide. A camera with no format the capturer can use is skipped.
    ///
    /// Not `LKRTCCameraVideoCapturer.captureDevices()`, which lists only single wide lenses, so the
    /// back camera could not zoom below 1×.
    private static func camera(front: Bool, small: Bool) -> (AVCaptureDevice, AVCaptureDevice.Format)? {
        let frontCameras = [frontCamera()].compactMap(\.self)
        let backCameras = AVCaptureDevice.backCameras()
        let candidates = front ? frontCameras : backCameras
        let other = front ? backCameras : frontCameras
        for device in candidates.isEmpty ? Array(other.prefix(1)) : candidates {
            if let format = format(in: LKRTCCameraVideoCapturer.supportedFormats(for: device), small: small) {
                return (device, format)
            }
        }
        return nil
    }

    /// The format nearest 1080p, or for a small capture the one nearest 640x480 in that format's
    /// shape.
    private static func format(in formats: [AVCaptureDevice.Format], small: Bool) -> AVCaptureDevice.Format? {
        let full = nearest(targetPixels, in: formats)
        guard small, let full else { return full }
        let shape = CMVideoFormatDescriptionGetDimensions(full.formatDescription)
        let sameShape = formats.filter { format in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return Int(size.width) * Int(shape.height) == Int(size.height) * Int(shape.width)
        }
        return nearest(smallPixels, in: sameShape)
    }

    /// A camera of the pair, in the binned 8-bit multi-camera format nearest 1080p, or for a small
    /// capture nearest 640x480 in that shape. On an iPhone 18 Pro Max two binned 1080p cameras cost
    /// the session 1.224 of its pressure budget and unbinned ones 2.379, and binned keeps the front
    /// camera's Center Stage and Portrait.
    private static func pairedCamera(
        _ lens: CallCameraLens, small: Bool
    ) -> (AVCaptureDevice, AVCaptureDevice.Format)? {
        guard let device = lens == .front ? frontCamera() : pairedBackCamera() else { return nil }
        let formats = device.formats.filter { format in
            format.isMultiCamSupported && format.isVideoBinned
                && format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 30 }
                && [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
                .contains(CMFormatDescriptionGetMediaSubType(format.formatDescription))
        }
        return format(in: formats, small: small).map { (device, $0) }
    }

    private static func frontCamera() -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
    }

    /// The back camera with the most lenses that runs beside the front one. The triple camera is
    /// in no such set on an iPhone 18 Pro Max, and started beside the front one it delivered no
    /// frames while LiveKit reported success, so there this is the dual wide (0.5× and 1×).
    private static func pairedBackCamera() -> AVCaptureDevice? {
        let order: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera,
        ]
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: order + [.builtInUltraWideCamera, .builtInTelephotoCamera], mediaType: .video,
            position: .unspecified)
        let pairable = discovery.supportedMultiCamDeviceSets
            .filter { set in
                set.count == 2 && set.contains { $0.position == .front && $0.deviceType == .builtInWideAngleCamera }
            }
            .flatMap { $0.filter { $0.position == .back } }
        return order.lazy.compactMap { type in pairable.first { $0.deviceType == type } }.first
    }

    private static func nearest(_ target: Int, in formats: [AVCaptureDevice.Format]) -> AVCaptureDevice.Format? {
        formats.min { lhs, rhs in
            abs(pixels(lhs) - target) < abs(pixels(rhs) - target)
        }
    }

    private static func pixels(_ format: AVCaptureDevice.Format) -> Int {
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        return Int(dimensions.width) * Int(dimensions.height)
    }

    /// Caps the frame rate, also when a dim room's longer exposures would lower it.
    private static func lockFrameRate(_ device: AVCaptureDevice, _ rate: Int) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        let duration = CMTime(value: 1, timescale: CMTimeScale(frameRate(rate, in: device.activeFormat)))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        device.unlockForConfiguration()
    }

    /// `rate`, kept inside what the camera's format can do, because a frame duration outside
    /// its range raises an exception.
    private static func frameRate(_ rate: Int, in format: AVCaptureDevice.Format) -> Int {
        let ranges = format.videoSupportedFrameRateRanges
        guard let lowest = ranges.map(\.minFrameRate).min(), let highest = ranges.map(\.maxFrameRate).max() else {
            return rate
        }
        return Int(min(max(Double(rate), lowest.rounded(.up)), highest))
    }
}

/// The app's two camera capturers, one per lane, each made the first time its lane runs. LiveKit
/// runs every capturer on one shared multi-camera session and never removes the output a new
/// capturer adds to it, so the app makes no others (spike, 2026-11-30).
private enum CallCapturers {
    static var made = CallByLane<(capturer: LKRTCCameraVideoCapturer, frames: CallCameraFrames)?>(repeating: nil)

    static var session: AVCaptureSession {
        capturer(.first).capturer.captureSession
    }

    static func capturer(_ lane: CallCameraLane) -> (capturer: LKRTCCameraVideoCapturer, frames: CallCameraFrames) {
        if let made = made[lane] { return made }
        let frames = CallCameraFrames()
        let capturer = LKRTCCameraVideoCapturer(delegate: frames)
        // Keeps the cameras sending while the partner's video plays in Picture in Picture.
        let session = capturer.captureSession
        if session.isMultitaskingCameraAccessSupported, !session.isMultitaskingCameraAccessEnabled {
            session.isMultitaskingCameraAccessEnabled = true
        }
        made[lane] = (capturer, frames)
        return (capturer, frames)
    }
}

private nonisolated extension AVCaptureDevice {
    /// Keeps focus and exposure on `point` as the scene changes, as they keep on the middle until a
    /// tap. Returns false when the camera can move neither.
    func focus(at point: CGPoint) -> Bool {
        let focuses = isFocusPointOfInterestSupported && isFocusModeSupported(.continuousAutoFocus)
        let exposes = isExposurePointOfInterestSupported && isExposureModeSupported(.continuousAutoExposure)
        guard focuses || exposes, (try? lockForConfiguration()) != nil else { return false }
        if focuses {
            focusPointOfInterest = point
            focusMode = .continuousAutoFocus
        }
        if exposes {
            exposurePointOfInterest = point
            exposureMode = .continuousAutoExposure
        }
        unlockForConfiguration()
        return true
    }
}

/// Hands one lane's frames to its video source, turned the way the phone is held (`CallHold`) and
/// cropped to the plan's shape (`CallCameraCrop`). It belongs to its capturer for the app's life, and
/// each call binds its own source.
private nonisolated final class CallCameraFrames: NSObject, LKRTCVideoCapturerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var source: LKRTCVideoSource?
    private var lens = CallCameraLens.front
    private var crop: CallCameraCrop?
    private var device: AVCaptureDevice?
    private var session: AVCaptureSession?
    private var run = CallLaneRun()
    private var onFirstFrame: (@MainActor @Sendable (Int) -> Void)?

    /// Starts the lane on `source`. Returns the start, which `onFirstFrame` hears of by its
    /// generation (`CallLaneRun`).
    func bind(
        source: LKRTCVideoSource, lens: CallCameraLens, device: AVCaptureDevice, session: AVCaptureSession,
        onFirstFrame: @escaping @MainActor @Sendable (Int) -> Void
    ) -> Int {
        lock.withLock {
            self.source = source
            self.lens = lens
            self.device = device
            self.session = session
            self.onFirstFrame = onFirstFrame
            return run.started()
        }
    }

    func withRun<Result>(_ body: (inout CallLaneRun) -> Result) -> Result {
        lock.withLock { body(&run) }
    }

    /// Turns the camera's connection on or off as the run says, which pauses the camera without a
    /// stop. On LiveKit's capture session queue, where the capturer's start makes the connection,
    /// so a pause before the start ends still lands on it, and the newest change lands last.
    func updateConnection() {
        LKRTCDispatcher.dispatchAsync(on: .typeCaptureSession) { @Sendable in
            let (device, session, isEnabled) = self.lock.withLock { (self.device, self.session, self.run.isEnabled) }
            guard let device, let session else { return }
            let connection = session.connections.first { connection in
                connection.inputPorts.contains { ($0.input as? AVCaptureDeviceInput)?.device === device }
            }
            if let connection, connection.isEnabled != isEnabled {
                connection.isEnabled = isEnabled
            }
        }
    }

    func setCrop(_ crop: CallCameraCrop?) {
        lock.withLock { self.crop = crop }
    }

    func capturer(_ capturer: LKRTCVideoCapturer, didCapture frame: LKRTCVideoFrame) {
        let (source, lens, crop, first) = lock.withLock {
            (source, lens, crop, run.frameArrived().flatMap { generation in
                onFirstFrame.map { ($0, generation) }
            })
        }
        guard let source else { return }
        if let (report, generation) = first {
            // Queued before the frame's own trip to the main thread, so the viewfinder knows the new
            // camera runs by the time it gets the frame.
            DispatchQueue.main.async { MainActor.assumeIsolated { report(generation) } }
        }
        let rotation = CallHoldSensor.hold.cameraRotation(lens)
        guard let crop, let pixels = frame.buffer as? LKRTCCVPixelBuffer else {
            source.capturer(capturer, didCapture: frame.rotation == rotation ? frame : LKRTCVideoFrame(
                buffer: frame.buffer, rotation: rotation, timeStampNs: frame.timeStampNs))
            return
        }
        source.capturer(capturer, didCapture: LKRTCVideoFrame(
            buffer: crop.crop(pixels, rotation: rotation), rotation: rotation, timeStampNs: frame.timeStampNs))
    }
}
