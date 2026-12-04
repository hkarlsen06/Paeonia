import AVFoundation
@preconcurrency import LiveKitWebRTC
import os
import QuartzCore
import Synchronization

/// The phone's cameras for a video call, one per camera lane, on `CallCaptureHardware`. Callers say
/// what to capture with `run`.
final class CallCameras {
    /// Sharp full screen on the partner's iPad. Through TURN, on a hot phone and on a weak
    /// connection, WebRTC sends it smaller (`CallVideoLimits`).
    private static let targetPixels = 1_920 * 1_080
    /// Front camera target in a pair (720p), cutting multi-cam sensor and ISP heat while back stays 1080p.
    private static let pairFrontTargetPixels = 1_280 * 720
    /// For a small capture (`CallCameraPlan.capturesSmall`).
    private static let smallPixels = 640 * 480

    static let canRunBoth = AVCaptureMultiCamSession.isMultiCamSupported
        && [CallCameraLens.front, .back].allSatisfy { pairedCamera($0, small: false) != nil }
    /// The square front camera, whose frames take the shape the partner's screen asks for (`setFrontShape`).
    static let frontTakesAnyShape = frontCamera?.formats.contains { $0.supportedDynamicAspectRatios.count > 1 } == true
    /// How long a camera may take to its first frame, beyond the 2.3 s the slowest took.
    static let firstFrameDeadline: Duration = .seconds(4)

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
    /// The back camera's flashlight didn't turn on when asked, such as on a phone too hot for it.
    var onTorchFailed: (() -> Void)?
    /// The effects iOS draws on a camera, read once it starts and again before it stops.
    var onEffects: ((CallCameraEffects) -> Void)?
    /// A camera of the pair failed to start, or sent no first frame in time, so both lanes stopped and
    /// the main camera should run alone. False when the camera found no format to run beside the other.
    var onPairFailed: ((_ hasFormat: Bool) -> Void)?
    /// A camera that runs alone failed to start, or sent no first frame in time, so it stopped and the
    /// person's camera should turn off.
    var onAloneFailed: (() -> Void)?
    /// Both cameras of the pair's newest starts sent a first frame.
    var onPairRan: (() -> Void)?
    /// A lone camera's restart at a new size failed, so it starts again at the size it had (`keptSize`).
    var onSizeKept: (() -> Void)?

    private struct Lane {
        var capture = CallLaneCapture.off
        var device: AVCaptureDevice?
        /// When the lane's capturer was asked to start, for `camera timing`, until its first frame.
        var askedAt: CFTimeInterval?
        /// Fails a camera that sends no first frame in time after its capture session started
        /// (`watchFirstFrame`).
        var firstFrameWatch: CallCaptureTimer?
        /// Whether the lane's lone camera was small before this start, when the start only changed its size.
        var resizedFrom: Bool?

        /// The lane runs a start of the pair that sent its first frame.
        var sentPairFrame: Bool {
            if case let .running(capture) = capture { capture.setup == .pair && askedAt == nil } else { false }
        }
    }

    private let hardware: any CallCaptureHardware
    private var lanes = CallByLane(repeating: Lane())
    /// The plan as the caller asked it, and the one that runs, which takes a size that failed back out (`keptSize`).
    private var asked = CallCapturePlan.off
    private var plan = CallCapturePlan.off
    /// A lone camera whose restart at a new size failed: the camera and the size it keeps while the plan asks
    /// that size of it, because the size followed how big a screen shows it, which the person never asked for.
    private var keptSize: (lens: CallCameraLens, isSmall: Bool)?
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
    /// Live observations of system camera effects (Portrait, Center Stage, Studio Light) per lane.
    private var effectObservations = CallByLane<[NSKeyValueObservation]>(repeating: [])
    /// The shape the square front camera's frames should take (`setFrontShape`), nil until the call says one.
    private var frontShape: (aspectRatio: CGFloat, sideways: Bool)?

    init(hardware: any CallCaptureHardware) {
        self.hardware = hardware
        hardware.onInterruption = { [weak self] isInterrupted in self?.setInterrupted(isInterrupted) }
    }

    /// Captures what `plan` says, from what runs now (`CallCaptureSteps`). Running the same plan
    /// again changes nothing.
    func run(_ plan: CallCapturePlan) {
        CallCameraTrace.shared.step("run the capture plan") { carryOut(plan) }
    }

    private func carryOut(_ asked: CallCapturePlan) {
        let previous = plan
        let wasCapturing = isCapturing
        self.asked = asked
        let plan = keepingSize(asked)
        self.plan = plan
        let resized = CallByLane { lane -> Bool? in
            guard case let .running(capture) = lanes[lane].capture, capture.setup == .alone, plan.setup == .alone,
                  plan.lanes[lane] == capture.lens, capture.isSmall != plan.isSmall
            else { return nil }
            return capture.isSmall
        }
        var started: Set<CallCameraLane> = []
        for step in CallCaptureSteps.steps(from: lanes.map(\.capture), to: plan, isInterrupted: isInterrupted) {
            if case let .start(lane, _) = step {
                started.insert(lane)
                take(step)
                lanes[lane].resizedFrom = resized[lane]
            } else {
                take(step)
            }
        }
        for lane in CallCameraLane.allCases {
            // A camera that just started took the rate with its start.
            if plan.maxFramesPerSecond[lane] != previous.maxFramesPerSecond[lane], !started.contains(lane),
               lanes[lane].capture != .off {
                hardware.setFrameRate(plan.maxFramesPerSecond[lane], of: lane)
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

    /// Focuses and exposes `lens` at `point`, from (0, 0) at the top left of the whole frame it sends to
    /// (1, 1), before the frame is turned. Returns false when it can do neither or doesn't run.
    func focus(_ lens: CallCameraLens, at point: CGPoint) -> Bool {
        guard let device = runningDevice(of: lens), device.canFocus else { return false }
        Self.onDevice(device) { _ = $0.focus(at: point) }
        return true
    }

    /// Turns the back camera's flashlight on or off. `onTorchChange` reports it once it does.
    func setTorch(_ isOn: Bool) {
        guard let backCamera else { return }
        Self.onDevice(backCamera) { [weak self] device in
            guard !device.setTorch(isOn), isOn else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.onTorchFailed?() }
            }
        }
    }

    /// Crops the square front camera's frames to the shape nearest `aspectRatio`, width over height as the
    /// partner sees them, with the phone held on its side when `sideways` (`CallFrameShape`). Each start takes
    /// it again, because a new format starts square. A camera with one shape ignores it.
    func setFrontShape(_ aspectRatio: CGFloat, sideways: Bool) {
        guard frontShape?.aspectRatio != aspectRatio || frontShape?.sideways != sideways else { return }
        frontShape = (aspectRatio, sideways)
        if let device = runningDevice(of: .front) {
            reshape(device)
        }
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
        let askedAt = CACurrentMediaTime()
        let started = hardware.start(lane, capture, fps: plan.maxFramesPerSecond[lane]) { [weak self] generation in
            self?.firstFrame(lane, generation)
        } ended: { [weak self] start, failed in
            self?.startEnded(lane, start, failed: failed)
        }
        guard let started else {
            CallStatsLog.note("camera \(capture.lens) \(capture.setup) has no device or format, so it does not start")
            _ = hardware.after(.zero) { [weak self] in self?.failed(lane, start: nil) }
            return
        }
        lanes[lane].capture = .running(capture)
        lanes[lane].device = started.device
        lanes[lane].askedAt = askedAt
        if let device = started.device {
            observeEffects(of: device, on: lane)
            if capture.lens == .back, device.hasTorch {
                observeTorch(of: device)
            }
        }
    }

    private func startEnded(_ lane: CallCameraLane, _ start: Int, failed: Bool) {
        guard hardware.run(of: lane)?.start == start, lanes[lane].capture != .off else { return }
        if failed {
            return self.failed(lane, start: start)
        }
        watchFirstFrame(of: lane)
        guard let device = lanes[lane].device else { return }
        if device.position == .front {
            reshape(device)
        }
        nonisolated(unsafe) let multiCam = CallCapturers.session as? AVCaptureMultiCamSession
        Self.onDevice(device) { [weak self] device in
            let began = CACurrentMediaTime()
            // A tap before the switch left its point on the device.
            _ = device.focus(at: CGPoint(x: 0.5, y: 0.5))
            let effects = CallCameraEffects(device: device)
            let line = Self.startLine(of: device, on: lane, effects: effects, multiCam: multiCam)
            CallCameraTrace.note(
                "focus and read the effects of the \(lane) lane took"
                    + " \(CallCameraTrace.milliseconds(CACurrentMediaTime() - began)) on the camera device queue")
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    CallStatsLog.note(line)
                    guard let self, self.hardware.run(of: lane)?.start == start else { return }
                    self.onEffects?(effects)
                }
            }
        }
    }

    private func stop(_ lane: CallCameraLane) {
        guard lanes[lane].capture != .off else { return }
        if let device = lanes[lane].device {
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
        }
        lanes[lane].firstFrameWatch?.cancel()
        effectObservations[lane] = []
        lanes[lane] = Lane()
        hardware.stop(lane)
    }

    private func pause(_ lane: CallCameraLane) {
        guard case let .running(capture) = lanes[lane].capture else { return }
        if lanes[lane].device?.position == .back {
            setTorch(false)
        }
        lanes[lane].capture = .paused(capture)
        // A paused camera sends no frame, so its deadline starts again when it resumes.
        lanes[lane].firstFrameWatch?.cancel()
        lanes[lane].firstFrameWatch = nil
        hardware.pause(lane)
    }

    private func resume(_ lane: CallCameraLane) {
        guard case let .paused(capture) = lanes[lane].capture else { return }
        lanes[lane].capture = .running(capture)
        hardware.resume(lane)
        watchFirstFrame(of: lane)
        // A paused camera missed the shapes asked meanwhile.
        if capture.lens == .front, let device = lanes[lane].device {
            reshape(device)
        }
    }

    private func firstFrame(_ lane: CallCameraLane, _ generation: Int) {
        guard hardware.run(of: lane)?.generation == generation,
              case let .running(capture) = lanes[lane].capture
        else { return }
        if let askedAt = lanes[lane].askedAt {
            let took = CallCameraTrace.milliseconds(CACurrentMediaTime() - askedAt)
            CallCameraTrace.note("the \(capture.lens) camera's first frame came \(took) after it was asked")
            lanes[lane].askedAt = nil
            if capture.setup == .pair, lanes.firstLane(where: { !$0.sentPairFrame }) == nil {
                onPairRan?()
            }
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
                    guard let self, self.hardware.run(of: lane)?.generation == generation else {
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
        lanes.firstLane { $0.capture != .off } != nil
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
            // An interrupted front camera sees no face, as a stopped one, and a share from another app can keep it so.
            if runningDevice(of: .front) != nil {
                CallHoldSensor.shared.faceCameraStopped { [weak self] in
                    self?.isInterrupted == false && CallFaceCamera.shared.isLive
                }
            }
            // A stopped camera sends no frame, so its deadline starts again once it runs.
            for lane in CallCameraLane.allCases {
                lanes[lane].firstFrameWatch?.cancel()
                lanes[lane].firstFrameWatch = nil
            }
        } else {
            // An interrupted camera sends no frame for a crop to land on, so the crop waits for this.
            if let device = runningDevice(of: .front) {
                reshape(device)
            }
            for lane in CallCameraLane.allCases {
                watchFirstFrame(of: lane)
            }
            // A new size waited for the cameras to run again.
            run(asked)
        }
    }
}

// MARK: Starts

extension CallCameras {
    /// `asked` with the size `keptSize` keeps, while it asks a lone camera of that lens for the size that failed.
    private func keepingSize(_ asked: CallCapturePlan) -> CallCapturePlan {
        guard let kept = keptSize, asked.setup == .alone, asked.lanes.firstLane(where: { $0 == kept.lens }) != nil,
              asked.isSmall != kept.isSmall
        else {
            keptSize = nil
            return asked
        }
        var plan = asked
        plan.isSmall = kept.isSmall
        return plan
    }

    /// Sets the front camera's crop to `frontShape`. Its first frame of the new shape follows about 80 ms
    /// later, after one or two of the old (device probe, 2026-12-03). The switch blocks its thread for 45 to
    /// 99 ms, and it runs on LiveKit's capture session queue, never between the steps of a start, which sets
    /// the output to the format's whole size (`CallFrameShape.uncrop`).
    private func reshape(_ device: AVCaptureDevice) {
        // A start still on its way would run after this crop and throw on it, and its end crops anyway.
        let lane = lanes.firstLane { $0.device === device }
        guard !isInterrupted, let (aspectRatio, sideways) = frontShape, let lane,
              hardware.run(of: lane)?.hasStartEnded == true
        else { return }
        let ratio = CallFrameShape.ratio(
            nearest: aspectRatio, sideways: sideways, in: device.activeFormat.supportedDynamicAspectRatios)
        CallFrameShape.asked.withLock { $0 = ratio.flatMap(CallFrameShape.sensorAspectRatio) }
        guard let ratio else { return }
        nonisolated(unsafe) let device = device
        LKRTCDispatcher.dispatchAsync(on: .typeCaptureSession) { @Sendable in
            let from = CallFrameShape.name(device.dynamicAspectRatio)
            guard let (took, error) = CallFrameShape.crop(device, to: ratio) else { return }
            CallCameraTrace.note(
                "the front camera's crop went from \(from) to \(CallFrameShape.name(ratio))"
                    + " in \(CallCameraTrace.milliseconds(took))"
                    + " for \(String(format: "%.2f", aspectRatio))\(sideways ? " on its side" : "")"
                    + (error.map { ", error \($0.localizedDescription)" } ?? ""))
        }
    }

    private func observeTorch(of device: AVCaptureDevice) {
        torchObservation = device.observe(\.isTorchActive, options: [.new]) { @Sendable [weak self] device, _ in
            let isOn = device.isTorchActive
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.onTorchChange?(isOn) }
            }
        }
    }

    /// Watches Portrait, Center Stage and Studio Light so a heat hint appears or clears live when the person
    /// toggles them in Control Center.
    private func observeEffects(of device: AVCaptureDevice, on lane: CallCameraLane) {
        let notify: @Sendable (AVCaptureDevice, NSKeyValueObservedChange<Bool>) -> Void = { [weak self] device, _ in
            Self.onDevice(device) { [weak self] device in
                let effects = CallCameraEffects(device: device)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.onEffects?(effects) }
                }
            }
        }
        effectObservations[lane] = [
            device.observe(\.isPortraitEffectActive, options: [.new], changeHandler: notify),
            device.observe(\.isCenterStageActive, options: [.new], changeHandler: notify),
            device.observe(\.isStudioLightActive, options: [.new], changeHandler: notify),
        ]
    }

    /// A camera that sends no frame in time while iOS lets it run failed, as one that failed its start
    /// did, so the partner never waits for it. A capture session waits behind the starts and stops before
    /// it, 4 s and more on a phone whose cameras restarted again and again (CallStats, 2026-12-01), so the
    /// deadline counts from the session's start. A stop or an interruption cancels the watch.
    private func watchFirstFrame(of lane: CallCameraLane) {
        guard !isInterrupted, case .running = lanes[lane].capture,
              lanes[lane].askedAt != nil, let run = hardware.run(of: lane), run.hasStartEnded, let start = run.start
        else { return }
        lanes[lane].firstFrameWatch?.cancel()
        lanes[lane].firstFrameWatch = hardware.after(Self.firstFrameDeadline) { [weak self] in
            guard let self, case .running = lanes[lane].capture, lanes[lane].askedAt != nil,
                  hardware.run(of: lane)?.start == start
            else { return }
            failed(lane, start: start)
        }
    }

    /// The camera the plan has on `lane` failed its start `start`, or found no device or format with
    /// `start` nil, unless the lane has moved on. A camera of a pair stops both lanes, so the main camera
    /// starts alone, also when it already served as the main camera alone, and a camera alone stops, so the
    /// person's camera turns off, unless its start only changed its size, when it starts again at the size it had.
    /// A camera the plan holds paused waits for its resume, which watches it again.
    private func failed(_ lane: CallCameraLane, start: Int?) {
        guard start == nil || hardware.run(of: lane)?.start == start else { return }
        // A camera paused before its start failed has nothing to resume, and the plan starts it again when it wants it.
        guard let wanted = plan.wanted[lane] else { return stop(lane) }
        let setup = if case let .running(capture) = lanes[lane].capture { capture.setup } else { wanted.setup }
        switch setup {
        case .pair:
            CallStatsLog.note("the \(lane) lane's camera of the pair did not start, so the main camera runs alone")
            for lane in CallCameraLane.allCases {
                stop(lane)
            }
            onPairFailed?(start != nil)
        case .alone:
            if let isSmall = lanes[lane].resizedFrom {
                CallStatsLog.note("the \(lane) lane's camera did not restart at its new size, so it keeps its old one")
                stop(lane)
                keptSize = (wanted.lens, isSmall)
                onSizeKept?()
                return run(asked)
            }
            CallStatsLog.note("the \(lane) lane's camera did not start, so the camera turns off")
            stop(lane)
            onAloneFailed?()
        }
    }
}

// MARK: Devices and formats

extension CallCameras {
    /// The `CallStats` line for a camera that started, with whether the session is the shared
    /// multi-camera one, which allows only formats that support several cameras at once, and what its
    /// cameras cost it.
    fileprivate nonisolated static func startLine(
        of device: AVCaptureDevice, on lane: CallCameraLane, effects: CallCameraEffects,
        multiCam: AVCaptureMultiCamSession?
    ) -> String {
        let format = device.activeFormat
        let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        return "camera \(device.position == .front ? "front" : "back") \(size.width)x\(size.height)"
            + " \(device.deviceType.rawValue) on the \(lane) lane"
            + ", binned \(format.isVideoBinned), effects supported \(effects.supported.line)"
            + ", active \(effects.active.line), multi-camera format \(format.isMultiCamSupported)"
            + ", shapes \(format.supportedDynamicAspectRatios.map(CallFrameShape.name))"
            + ", multi-camera session \(multiCam != nil)"
            + (multiCam.map {
                String(format: ", hardware cost %.3f, pressure cost %.3f", $0.hardwareCost, $0.systemPressureCost)
            } ?? "")
    }

    /// Locking a running camera for configuration waits on its capture session: 140 to 150 ms on the
    /// main thread of an iPhone 18 Pro each time the back camera joined the front one (CallStats,
    /// 2026-12-01), which hitched the stage's motion. So a camera's settings and reads run here.
    fileprivate nonisolated static let deviceQueue = DispatchQueue(
        label: "no.paeonia.calls.camera-device", qos: .userInitiated)

    fileprivate nonisolated static func onDevice(
        _ device: AVCaptureDevice, _ work: @escaping @Sendable (AVCaptureDevice) -> Void
    ) {
        nonisolated(unsafe) let device = device
        deviceQueue.async { work(device) }
    }

    static func camera(for capture: CallLensCapture) -> (AVCaptureDevice, AVCaptureDevice.Format)? {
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
        let frontCameras = [frontCamera].compactMap(\.self)
        let candidates = front ? frontCameras : backCameras
        let other = front ? backCameras : frontCameras
        for device in candidates.isEmpty ? Array(other.prefix(1)) : candidates {
            if let format = format(in: LKRTCCameraVideoCapturer.supportedFormats(for: device), small: small) {
                return (device, format)
            }
        }
        return nil
    }

    /// The format nearest `target`, or for a small capture the one nearest 640x480 in that format's
    /// shape. On a camera that crops to several shapes while it runs, such as the square front camera, only
    /// those formats count (`CallFrameShape`).
    private static func format(
        in formats: [AVCaptureDevice.Format], target: Int = targetPixels, small: Bool
    ) -> AVCaptureDevice.Format? {
        let shaping = formats.filter { $0.supportedDynamicAspectRatios.count > 1 }
        let formats = shaping.isEmpty ? formats : shaping
        let full = nearest(target, in: formats)
        guard small, let full else { return full }
        let shape = CMVideoFormatDescriptionGetDimensions(full.formatDescription)
        let sameShape = formats.filter { format in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return Int(size.width) * Int(shape.height) == Int(size.height) * Int(shape.width)
        }
        return nearest(smallPixels, in: sameShape)
    }

    /// A camera of the pair, in the binned 8-bit multi-camera format nearest 1080p for the back camera and
    /// 720p for the front camera (or nearest 640x480 in that shape for a small capture). Running the front
    /// inset at 720p cuts multi-camera sensor and ISP pressure while keeping the back camera sharp and keeping
    /// the front camera's Center Stage and Portrait support.
    private static func pairedCamera(
        _ lens: CallCameraLens, small: Bool
    ) -> (AVCaptureDevice, AVCaptureDevice.Format)? {
        guard let device = lens == .front ? frontCamera : pairedBackCamera else { return nil }
        let formats = device.formats.filter { format in
            format.isMultiCamSupported && format.isVideoBinned
                && format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 30 }
                && [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
                .contains(CMFormatDescriptionGetMediaSubType(format.formatDescription))
        }
        let target = lens == .front ? pairFrontTargetPixels : targetPixels
        return format(in: formats, target: target, small: small).map { (device, $0) }
    }

    /// Found once, because the discovery asks the media server on the main thread each time.
    private static let backCameras = AVCaptureDevice.backCameras()

    /// The square front camera, whose frames take the partner's tile's shape (`CallFrameShape`), or the
    /// wide-angle one on a phone without it. Found once, because the discovery asks the media server on the
    /// main thread each time.
    private static let frontCamera = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .front)
        ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)

    /// The back camera with the most lenses that runs beside the front one. The triple camera is in no
    /// such set beside either front camera on an iPhone 18 Pro or Pro Max, and started beside the front
    /// one it delivered no frames while LiveKit reported success, so there this is the dual wide (0.5×
    /// and 1×). Found once, because the discovery asks the media server on the main thread each time, and every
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
                set.count == 2 && set.contains { $0.uniqueID == frontCamera?.uniqueID }
            }
            .flatMap { $0.filter { $0.position == .back } }
        return order.lazy.compactMap { type in pairable.first { $0.deviceType == type } }.first
    }()

    private static func nearest(_ target: Int, in formats: [AVCaptureDevice.Format]) -> AVCaptureDevice.Format? {
        formats.min { lhs, rhs in
            abs(pixels(lhs) - target) < abs(pixels(rhs) - target)
        }
    }

    /// A square format that crops counts as its 16:9 crop, the shape it sends most, so 1920x1920 sends
    /// 1920x1080 as the wide-angle camera's 1080p did.
    private static func pixels(_ format: AVCaptureDevice.Format) -> Int {
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let (width, height) = (Int(dimensions.width), Int(dimensions.height))
        return format.supportedDynamicAspectRatios.count > 1 ? width * min(height, width * 9 / 16) : width * height
    }

    /// Caps the frame rate, also when a dim room's longer exposures would lower it.
    nonisolated static func lockFrameRate(_ device: AVCaptureDevice, _ rate: Int) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        let duration = CMTime(value: 1, timescale: CMTimeScale(frameRate(rate, in: device.activeFormat)))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        device.unlockForConfiguration()
    }

    /// `rate`, kept inside what the camera's format can do, because a frame duration outside
    /// its range raises an exception.
    nonisolated static func frameRate(_ rate: Int, in format: AVCaptureDevice.Format) -> Int {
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

    /// Turns the flashlight on or off. Returns whether it is as asked.
    @discardableResult
    func setTorch(_ isOn: Bool) -> Bool {
        guard hasTorch else { return false }
        guard (torchMode == .on) != isOn else { return true }
        guard (try? lockForConfiguration()) != nil else { return false }
        defer { unlockForConfiguration() }
        guard isOn else {
            torchMode = .off
            return true
        }
        // Throws while the phone is too hot for the flashlight.
        return (try? setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)) != nil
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
