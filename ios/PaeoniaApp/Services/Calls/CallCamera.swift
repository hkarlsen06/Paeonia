import AVFoundation
@preconcurrency import LiveKitWebRTC
import Synchronization

/// The phone's camera for a video call. Frames go to the call's video source.
final class CallCamera {
    /// Sharp full screen on the partner's iPad. Through TURN, on a hot phone and on a weak
    /// connection, WebRTC sends it smaller (`CallVideoLimits`).
    private static let targetPixels = 1_920 * 1_080
    /// For a camera the partner shows small (`CallShownSize`), and dimmed in sleep mode.
    private static let smallPixels = 640 * 480

    /// True when iOS stops the running camera for now, such as when the app leaves the screen
    /// without Picture in Picture or another app takes the camera, and false when it sends again.
    var onInterruption: ((Bool) -> Void)?
    /// The back camera's flashlight went on or off. iOS turns it off when the phone gets too hot,
    /// and while the camera is stopped for now.
    var onTorchChange: ((Bool) -> Void)?
    /// The effects iOS draws on the camera, read once it starts and again before it stops.
    var onEffects: ((CallCameraEffects) -> Void)?
    /// Captures about 640x480 instead of 1080p, in the same shape, so the viewfinder and the
    /// partner's picture keep theirs. The call asks for it while the partner shows the camera
    /// small and in sleep mode. A running camera takes a change at its next start.
    var capturesSmall = false

    private let capturer: LKRTCCameraVideoCapturer
    /// The capturer holds its delegate weakly.
    private let frames: CallCameraFrames
    private var isCapturing = false
    private var isInterrupted = false
    /// The running camera, so its frame rate can change without a restart.
    private var device: AVCaptureDevice?
    /// The back camera while it runs, so the call screen can zoom it.
    private var backCamera: AVCaptureDevice?
    /// The back camera's zoom, which it takes again at each start, such as after the front camera.
    private var backZoom = 1.0
    private var torchObservation: NSKeyValueObservation?
    private var startedSmall = false
    /// Lowered while the phone is hot, shown small and in sleep mode (`CallVideoLimits`).
    private var maxFramesPerSecond = 30
    private var observers: [any NSObjectProtocol] = []

    init(source: LKRTCVideoSource) {
        frames = CallCameraFrames(source: source)
        capturer = LKRTCCameraVideoCapturer(delegate: frames)
        let session = capturer.captureSession
        // Keeps the camera sending while the partner's video plays in Picture in Picture.
        if session.isMultitaskingCameraAccessSupported {
            session.isMultitaskingCameraAccessEnabled = true
        }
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

    /// Starts the front or back camera, or switches to it. `onStarted` runs on the main thread
    /// once frames come from that camera, with what the back camera can change: its zoom, which
    /// starts where the person last left it, and its flashlight, which starts off. Focus starts in
    /// the middle.
    ///
    /// A switch stops the running camera first. The capturer removes only inputs for the camera
    /// it is starting, so starting over a running one leaves the old connection on the shared
    /// multi-camera session, and adding the new one throws.
    func start(front: Bool, onStarted: @escaping @MainActor @Sendable (CallBackCamera?) -> Void) {
        guard case let (device, format)? = Self.camera(front: front, small: capturesSmall) else { return }
        stop()
        isCapturing = true
        CallHoldSensor.shared.setUsed(true, by: .camera)
        frames.isFront.store(front, ordering: .relaxed)
        self.device = device
        startedSmall = capturesSmall
        backCamera = front ? nil : device
        if !front, device.hasTorch {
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
            fps: Self.frameRate(maxFramesPerSecond, in: format),
            completionHandler: { @Sendable [weak self] _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        // After the capturer's start, which sets a zoom of its own.
                        onStarted(self?.startedBackCamera())
                        if let self, let device = self.device {
                            // A tap before the switch left its point on the device.
                            _ = device.focus(at: CGPoint(x: 0.5, y: 0.5))
                            self.noteEffects(of: device, isStarting: true)
                        }
                    }
                }
            }
        )
    }

    /// The running camera captures at the size it had before `capturesSmall` changed. False
    /// while `stop()` reports the end of an interruption, because no camera runs then.
    var needsRestart: Bool {
        device != nil && startedSmall != capturesSmall
    }

    func stop() {
        if isCapturing, let device {
            noteEffects(of: device, isStarting: false)
        }
        torchObservation = nil
        setTorch(false)
        backCamera = nil
        device = nil
        setInterrupted(false)
        guard isCapturing else { return }
        isCapturing = false
        CallHoldSensor.shared.setUsed(false, by: .camera)
        capturer.stopCapture()
    }

    /// Caps the frame rate the camera captures at, now and for the next start.
    func setMaxFramesPerSecond(_ rate: Int) {
        guard rate != maxFramesPerSecond else { return }
        maxFramesPerSecond = rate
        guard let device, (try? device.lockForConfiguration()) != nil else { return }
        let duration = CMTime(value: 1, timescale: CMTimeScale(Self.frameRate(rate, in: device.activeFormat)))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        device.unlockForConfiguration()
    }

    private func setInterrupted(_ interrupted: Bool) {
        guard interrupted != isInterrupted, !interrupted || isCapturing else { return }
        isInterrupted = interrupted
        onInterruption?(interrupted)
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

    /// Zooms the back camera to `factor`, kept inside its range. Returns the zoom it set, or nil
    /// when the back camera is not running or would not take it.
    func setZoom(_ factor: Double) -> Double? {
        guard let applied = backCamera?.setZoom(factor) else { return nil }
        backZoom = applied
        return applied
    }

    /// Focuses and exposes the running camera at `point`, from (0, 0) at the top left of its frame
    /// to (1, 1), before the frame is turned. Returns false when the camera can do neither.
    func focus(at point: CGPoint) -> Bool {
        device?.focus(at: point) ?? false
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

    /// Logs the effects at the start, under `CallStats`, with whether LiveKit's capturer runs a
    /// multi-camera session, which allows only formats that support several cameras at once.
    private func noteEffects(of device: AVCaptureDevice, isStarting: Bool) {
        let effects = CallCameraEffects(device: device)
        if isStarting {
            let format = device.activeFormat
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            CallStatsLog.note(
                "camera \(device.position == .front ? "front" : "back") \(size.width)x\(size.height)"
                    + " effects supported \(effects.supported.line), active \(effects.active.line)"
                    + ", multi-camera format \(format.isMultiCamSupported)"
                    + ", multi-camera session \(capturer.captureSession is AVCaptureMultiCamSession)"
            )
        }
        onEffects?(effects)
    }

    private func startedBackCamera() -> CallBackCamera? {
        guard let backCamera else { return nil }
        let state = CallBackCamera(zoom: backCamera.zoom(to: backZoom), isTorchOn: backCamera.hasTorch ? false : nil)
        return state == CallBackCamera() ? nil : state
    }

    /// The front camera, or the back camera that joins the most lenses, so zooming out reaches the
    /// ultra wide. A camera with no format the capturer can use is skipped.
    ///
    /// Not `LKRTCCameraVideoCapturer.captureDevices()`, which lists only single wide lenses, so the
    /// back camera could not zoom below 1×.
    private static func camera(front: Bool, small: Bool) -> (AVCaptureDevice, AVCaptureDevice.Format)? {
        let frontCameras = [AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)]
            .compactMap(\.self)
        let backCameras = AVCaptureDevice.backCameras()
        let candidates = front ? frontCameras : backCameras
        let other = front ? backCameras : frontCameras
        for device in candidates.isEmpty ? Array(other.prefix(1)) : candidates {
            if let format = format(for: device, small: small) {
                return (device, format)
            }
        }
        return nil
    }

    /// The format nearest 1080p, or for a small capture the one nearest 640x480 in that format's
    /// shape.
    private static func format(for device: AVCaptureDevice, small: Bool) -> AVCaptureDevice.Format? {
        let formats = LKRTCCameraVideoCapturer.supportedFormats(for: device)
        let full = nearest(targetPixels, in: formats)
        guard small, let full else { return full }
        let shape = CMVideoFormatDescriptionGetDimensions(full.formatDescription)
        let sameShape = formats.filter { format in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return Int(size.width) * Int(shape.height) == Int(size.height) * Int(shape.width)
        }
        return nearest(smallPixels, in: sameShape)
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

/// Whether the camera's format supports the effects iOS draws itself, and which of them run.
/// The person turns them on in Control Center, and Paeonia's `voip` background mode makes
/// Portrait, Center Stage and reactions available without an Info.plist key.
nonisolated struct CallCameraEffects: Equatable, Sendable {
    struct Flags: Encodable, Equatable, Sendable {
        let portrait: Bool
        let centerStage: Bool
        let studioLight: Bool
        let reactions: Bool

        var line: String {
            "portrait \(portrait) center stage \(centerStage) studio light \(studioLight) reactions \(reactions)"
        }

        enum CodingKeys: String, CodingKey {
            case portrait
            case centerStage = "center_stage"
            case studioLight = "studio_light"
            case reactions
        }
    }

    let supported: Flags
    let active: Flags

    init(device: AVCaptureDevice) {
        let format = device.activeFormat
        supported = Flags(
            portrait: format.isPortraitEffectSupported,
            centerStage: format.isCenterStageSupported,
            studioLight: format.isStudioLightSupported,
            reactions: format.reactionEffectsSupported
        )
        active = Flags(
            portrait: device.isPortraitEffectActive,
            centerStage: device.isCenterStageActive,
            studioLight: device.isStudioLightActive,
            // True when reactions are on and the format supports them.
            reactions: device.canPerformReactionEffects
        )
    }
}

/// Hands the camera's frames to the call's video source, turned the way the phone is held
/// (`CallHold`).
private nonisolated final class CallCameraFrames: NSObject, LKRTCVideoCapturerDelegate, @unchecked Sendable {
    let isFront = Atomic(true)
    private let source: LKRTCVideoSource

    init(source: LKRTCVideoSource) {
        self.source = source
    }

    func capturer(_ capturer: LKRTCVideoCapturer, didCapture frame: LKRTCVideoFrame) {
        let rotation = CallHoldSensor.hold.cameraRotation(front: isFront.load(ordering: .relaxed))
        source.capturer(capturer, didCapture: frame.rotation == rotation ? frame : LKRTCVideoFrame(
            buffer: frame.buffer, rotation: rotation, timeStampNs: frame.timeStampNs))
    }
}
