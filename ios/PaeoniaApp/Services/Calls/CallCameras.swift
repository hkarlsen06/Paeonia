import AVFoundation
@preconcurrency import LiveKitWebRTC
import os
import QuartzCore

/// The phone's cameras for a video call, one per camera lane. Frames go to each lane's video
/// source. The only code that touches LiveKit's capturers, their capture session and the camera
/// devices: callers say what to capture with `run`.
final class CallCameras {
    /// Sharp full screen on the partner's iPad. Through TURN, on a hot phone and on a weak
    /// connection, WebRTC sends it smaller (`CallVideoLimits`).
    private static let targetPixels = 1_920 * 1_080
    /// For a small capture (`CallCameraPlan.capturesSmall`).
    private static let smallPixels = 640 * 480

    static let canRunBoth = AVCaptureMultiCamSession.isMultiCamSupported
        && [CallCameraLens.front, .back].allSatisfy { pairedCamera($0, small: false) != nil }
    /// How long a camera of the pair may take to its first frame, beyond the 2.3 s the slowest took.
    static let pairFirstFrameDeadline: Duration = .seconds(4)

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
    /// A camera of the pair failed to start, or sent no first frame in time, so both lanes stopped and
    /// the main camera should run alone. False when the camera found no format to run beside the other.
    var onPairFailed: ((_ hasFormat: Bool) -> Void)?

    private struct Lane {
        var capture = CallLaneCapture.off
        var device: AVCaptureDevice?
        /// When the lane's capturer was asked to start, for `camera timing`, until its first frame.
        var askedAt: CFTimeInterval?
        /// Fails a camera of the pair that sends no first frame in time after its capture session
        /// started (`watchFirstFrame`).
        var firstFrameWatch: Task<Void, Never>?
    }

    private let sources: CallByLane<LKRTCVideoSource>
    private var lanes = CallByLane(repeating: Lane())
    private var plan = CallCapturePlan.off
    private var isInterrupted = false
    /// The back camera's zoom, which it takes again at each start, such as after the front camera.
    private var backZoom = 1.0
    /// The back camera's zoom range and stops as its last start reported them, so a zoom is kept
    /// inside its range without asking the device.
    private var backCameraZoom: CameraZoom?
    /// The newest zoom a drag asked for that the device queue has not set yet, so a drag queues at
    /// most one lock behind the one that runs.
    private let pendingZoom = OSAllocatedUnfairLock<Double?>(initialState: nil)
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
        CallCameraTrace.shared.step("run the capture plan") { carryOut(plan) }
    }

    private func carryOut(_ plan: CallCapturePlan) {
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
                let rate = plan.maxFramesPerSecond
                Self.onDevice(device) { Self.lockFrameRate($0, rate) }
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
        guard let backCamera, let applied = backCameraZoom?.clamped(factor) else { return nil }
        backZoom = applied
        let pending = pendingZoom
        let isQueued = pending.withLock { zoom in
            defer { zoom = applied }
            return zoom != nil
        }
        if !isQueued {
            Self.onDevice(backCamera) { device in
                if let zoom = pending.withLock({ zoom in defer { zoom = nil }; return zoom }) {
                    _ = device.setZoom(zoom)
                }
            }
        }
        return applied
    }

    /// Focuses and exposes `lens` at `point`, from (0, 0) at the top left of the frame it sends to
    /// (1, 1), before the frame is turned. Returns false when it can do neither or doesn't run.
    func focus(_ lens: CallCameraLens, at point: CGPoint) -> Bool {
        guard let device = runningDevice(of: lens), device.canFocus else { return false }
        guard let lane = plan.lanes.firstLane(where: { $0 == lens }), let crop = plan.crops[lane] else {
            Self.onDevice(device) { _ = $0.focus(at: point) }
            return true
        }
        let size = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let window = crop.window(
            width: Int(size.width), height: Int(size.height), rotation: CallHoldSensor.hold.cameraRotation(lens))
        let inFrame = CGPoint(
            x: (window.minX + point.x * window.width) / CGFloat(size.width),
            y: (window.minY + point.y * window.height) / CGFloat(size.height)
        )
        Self.onDevice(device) { _ = $0.focus(at: inFrame) }
        return true
    }

    /// Turns the back camera's flashlight on or off. `onTorchChange` reports it once it does.
    func setTorch(_ isOn: Bool) {
        guard let backCamera else { return }
        Self.onDevice(backCamera) { $0.setTorch(isOn) }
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
        let trace = CallCameraTrace.shared
        let found = trace.step("find the camera and format", " of the \(capture.lens) camera") {
            Self.camera(for: capture)
        }
        guard let (device, format) = found else {
            CallStatsLog.note("camera \(capture.lens) \(capture.setup) has no device or format, so it does not start")
            Task { [weak self] in self?.pairFailed(lane, start: nil) }
            return
        }
        let (capturer, frames) = trace.step("get the capturer", " of the \(lane) lane") { CallCapturers.capturer(lane) }
        lanes[lane].capture = .running(capture)
        lanes[lane].device = device
        let askedAt = CACurrentMediaTime()
        lanes[lane].askedAt = askedAt
        let start = frames.bind(
            source: sources[lane], lens: capture.lens, device: device, session: capturer.captureSession
        ) { [weak self] generation in
            self?.firstFrame(lane, generation)
        }
        if capture.lens == .back, device.hasTorch {
            observeTorch(of: device)
        }
        capturer.startCapture(
            with: device,
            format: format,
            fps: Self.frameRate(plan.maxFramesPerSecond, in: format),
            completionHandler: { @Sendable [weak self] error in
                let took = CallCameraTrace.milliseconds(CACurrentMediaTime() - askedAt)
                CallCameraTrace.note("the \(capture.lens) camera's capture session started \(took) after it was asked")
                frames.withRun { $0.startEnded(start) }
                frames.updateConnection()
                let failed = error != nil
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.startEnded(lane, start, failed: failed) }
                }
            }
        )
    }

    private func startEnded(_ lane: CallCameraLane, _ start: Int, failed: Bool) {
        guard CallCapturers.made[lane]?.frames.withRun({ $0.start }) == start, let device = lanes[lane].device else {
            return
        }
        if failed, plan.setup == .pair {
            return pairFailed(lane, start: start)
        }
        // A capture session waits behind the starts and stops before it, 4 s and more on a phone
        // whose cameras restarted again and again (CallStats, 2026-12-01), so the deadline counts
        // from here.
        if case let .running(capture) = lanes[lane].capture, capture.setup == .pair, lanes[lane].askedAt != nil {
            watchFirstFrame(of: lane, start: start)
        }
        let isMultiCam = CallCapturers.session is AVCaptureMultiCamSession
        Self.onDevice(device) { [weak self] device in
            let began = CACurrentMediaTime()
            // A tap before the switch left its point on the device.
            _ = device.focus(at: CGPoint(x: 0.5, y: 0.5))
            let effects = CallCameraEffects(device: device)
            let line = Self.startLine(of: device, on: lane, effects: effects, isMultiCam: isMultiCam)
            CallCameraTrace.note(
                "focus and read the effects of the \(lane) lane took"
                    + " \(CallCameraTrace.milliseconds(CACurrentMediaTime() - began)) on the camera device queue")
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    CallStatsLog.note(line)
                    guard CallCapturers.made[lane]?.frames.withRun({ $0.start }) == start else { return }
                    self?.onEffects?(effects)
                }
            }
        }
    }

    private func stop(_ lane: CallCameraLane) {
        guard let device = lanes[lane].device else { return }
        if case .running = lanes[lane].capture {
            Self.onDevice(device) { [weak self] device in
                let effects = CallCameraEffects(device: device)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.onEffects?(effects) }
                }
            }
        }
        if device.position == .back {
            setTorch(false)
            torchObservation = nil
        }
        lanes[lane].firstFrameWatch?.cancel()
        lanes[lane] = Lane()
        guard let (capturer, frames) = CallCapturers.made[lane] else { return }
        frames.stop()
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
        if let askedAt = lanes[lane].askedAt {
            let took = CallCameraTrace.milliseconds(CACurrentMediaTime() - askedAt)
            CallCameraTrace.note("the \(capture.lens) camera's first frame came \(took) after it was asked")
            lanes[lane].askedAt = nil
        }
        guard capture.lens == .back, let device = lanes[lane].device else {
            return CallCameraTrace.shared.step("take the first frame", " of the \(capture.lens) camera") {
                onStarted?(lane, capture.lens, nil)
            }
        }
        // After the capturer's start, which sets a zoom of its own.
        let zoom = backZoom
        Self.onDevice(device) { [weak self] device in
            let state = CallBackCamera(zoom: device.zoom(to: zoom), isTorchOn: device.hasTorch ? false : nil)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, CallCapturers.made[lane]?.frames.withRun({ $0.generation }) == generation else {
                        return
                    }
                    self.backCameraZoom = state.zoom
                    CallCameraTrace.shared.step("take the first frame", " of the back camera") {
                        self.onStarted?(lane, .back, state == CallBackCamera() ? nil : state)
                    }
                }
            }
        }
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
        if interrupted {
            // A stopped camera sends no frame, so its deadline starts again once it runs.
            for lane in CallCameraLane.allCases {
                lanes[lane].firstFrameWatch?.cancel()
            }
        } else {
            for lane in CallCameraLane.allCases {
                guard lanes[lane].firstFrameWatch != nil, lanes[lane].askedAt != nil,
                      let start = CallCapturers.made[lane]?.frames.withRun({ $0.start })
                else { continue }
                watchFirstFrame(of: lane, start: start)
            }
            // A new size waited for the cameras to run again.
            run(plan)
        }
    }
}

// MARK: Starts

extension CallCameras {
    private func observeTorch(of device: AVCaptureDevice) {
        torchObservation = device.observe(\.isTorchActive, options: [.new]) { @Sendable [weak self] device, _ in
            let isOn = device.isTorchActive
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.onTorchChange?(isOn) }
            }
        }
    }

    /// A camera of the pair whose start `start` sends no frame in time failed. A stop cancels the watch.
    private func watchFirstFrame(of lane: CallCameraLane, start: Int) {
        lanes[lane].firstFrameWatch = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.pairFirstFrameDeadline)) != nil, let self,
                  case .running = lanes[lane].capture, lanes[lane].askedAt != nil,
                  CallCapturers.made[lane]?.frames.withRun({ $0.start }) == start
            else { return }
            pairFailed(lane, start: start)
        }
    }

    /// Stops both lanes when a camera of the pair failed its start `start`, or found no format with
    /// `start` nil, unless the lanes have moved on, so the main camera can start alone.
    private func pairFailed(_ lane: CallCameraLane, start: Int?) {
        guard plan.setup == .pair, start == nil || CallCapturers.made[lane]?.frames.withRun({ $0.start }) == start
        else { return }
        CallStatsLog.note("the \(lane) lane's camera of the pair did not start, so the main camera runs alone")
        for lane in CallCameraLane.allCases {
            stop(lane)
        }
        onPairFailed?(start != nil)
    }
}

// MARK: Devices and formats

extension CallCameras {
    /// The `CallStats` line for a camera that started, with whether the session is the shared
    /// multi-camera one, which allows only formats that support several cameras at once.
    fileprivate nonisolated static func startLine(
        of device: AVCaptureDevice, on lane: CallCameraLane, effects: CallCameraEffects, isMultiCam: Bool
    ) -> String {
        let format = device.activeFormat
        let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        return "camera \(device.position == .front ? "front" : "back") \(size.width)x\(size.height)"
            + " on the \(lane) lane"
            + ", binned \(format.isVideoBinned), effects supported \(effects.supported.line)"
            + ", active \(effects.active.line), multi-camera format \(format.isMultiCamSupported)"
            + ", multi-camera session \(isMultiCam)"
    }

    /// Locking a running camera for configuration waits on its capture session: 140 to 150 ms on the
    /// main thread of an iPhone 18 Pro each time the back camera joined the front one (CallStats,
    /// 2026-12-01), which hitched the stage's motion. So a camera's settings and reads run here.
    fileprivate static let deviceQueue = DispatchQueue(label: "no.paeonia.calls.camera-device", qos: .userInitiated)

    fileprivate static func onDevice(_ device: AVCaptureDevice, _ work: @escaping @Sendable (AVCaptureDevice) -> Void) {
        nonisolated(unsafe) let device = device
        deviceQueue.async { work(device) }
    }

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
        guard let device = lens == .front ? frontCamera() : pairedBackCamera else { return nil }
        let formats = device.formats.filter { format in
            format.isMultiCamSupported && format.isVideoBinned
                && format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 30 }
                && [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
                .contains(CMFormatDescriptionGetMediaSubType(format.formatDescription))
        }
        return format(in: formats, small: small).map { (device, $0) }
    }

    /// Found once, because the discovery asks the media server on the main thread each time.
    private static let backCameras = AVCaptureDevice.backCameras()

    private static func frontCamera() -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
    }

    /// The back camera with the most lenses that runs beside the front one. The triple camera is
    /// in no such set on an iPhone 18 Pro Max, and started beside the front one it delivered no
    /// frames while LiveKit reported success, so there this is the dual wide (0.5× and 1×). Found
    /// once, because the discovery asks the media server on the main thread each time, and every
    /// flip to both cameras started the back camera with it.
    private static let pairedBackCamera: AVCaptureDevice? = {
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
    }()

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
    private nonisolated static func lockFrameRate(_ device: AVCaptureDevice, _ rate: Int) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        let duration = CMTime(value: 1, timescale: CMTimeScale(frameRate(rate, in: device.activeFormat)))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        device.unlockForConfiguration()
    }

    /// `rate`, kept inside what the camera's format can do, because a frame duration outside
    /// its range raises an exception.
    private nonisolated static func frameRate(_ rate: Int, in format: AVCaptureDevice.Format) -> Int {
        let ranges = format.videoSupportedFrameRateRanges
        guard let lowest = ranges.map(\.minFrameRate).min(), let highest = ranges.map(\.maxFrameRate).max() else {
            return rate
        }
        return Int(min(max(Double(rate), lowest.rounded(.up)), highest))
    }
}

private nonisolated extension AVCaptureDevice {
    /// Whether the camera can move its focus or exposure to a point.
    var canFocus: Bool {
        (isFocusPointOfInterestSupported && isFocusModeSupported(.continuousAutoFocus))
            || (isExposurePointOfInterestSupported && isExposureModeSupported(.continuousAutoExposure))
    }

    /// Turns the flashlight on or off.
    func setTorch(_ isOn: Bool) {
        guard hasTorch, (torchMode == .on) != isOn, (try? lockForConfiguration()) != nil else { return }
        if isOn {
            // Throws while the phone is too hot for the flashlight.
            try? setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
        } else {
            torchMode = .off
        }
        unlockForConfiguration()
    }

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
