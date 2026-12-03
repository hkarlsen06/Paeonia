import AVFoundation
@preconcurrency import LiveKitWebRTC
import QuartzCore

/// The capture session and cameras `CallCameras` runs, and the clock it waits on. The phone's are
/// `CallLiveCapture`. The simulator has no camera, so a test runs a fake with a real phone's
/// timings instead (`CallCameraStressTests`).
protocol CallCaptureHardware: AnyObject {
    /// The phone can run the front and the back camera at once.
    var canRunBoth: Bool { get }
    /// The front camera crops its frames to the shape the partner's screen asks for (`CallFrameShape`).
    var frontTakesAnyShape: Bool { get }
    /// True when iOS stops every camera for now, and false when they send again.
    var onInterruption: ((Bool) -> Void)? { get set }

    /// Starts `lane`'s capturer on the camera and format `capture` wants, at `fps`. Returns the
    /// start (`CallLaneRun.start`) and the camera, which a fake has none of, or nil when the phone has
    /// no camera or format for `capture`. `ended` hears when the capture session has carried out the
    /// start, and `firstFrame` the generation of each first frame (`CallLaneRun.frameArrived`).
    func start(
        _ lane: CallCameraLane, _ capture: CallLensCapture, fps: Int,
        firstFrame: @escaping @MainActor @Sendable (Int) -> Void,
        ended: @escaping @MainActor @Sendable (_ start: Int, _ failed: Bool) -> Void
    ) -> (start: Int, device: AVCaptureDevice?)?
    func stop(_ lane: CallCameraLane)
    /// Turns the lane's connection off, which pauses its camera without a stop.
    func pause(_ lane: CallCameraLane)
    func resume(_ lane: CallCameraLane)
    /// The lane's run as the main thread last set it, or nil before its first start.
    func run(of lane: CallCameraLane) -> CallLaneRun?
    /// Caps the frame rate of the lane's camera, on the capture session behind the starts and stops
    /// already asked for, so a newer start's rate stays.
    func setFrameRate(_ rate: Int, of lane: CallCameraLane)
    /// Runs `work` after `delay`, unless the timer is cancelled first.
    func after(_ delay: Duration, _ work: @escaping () -> Void) -> CallCaptureTimer
}

/// A wait `CallCaptureHardware.after` started.
struct CallCaptureTimer {
    let cancel: () -> Void
}

/// The phone's capturers (`CallCapturers`), which LiveKit runs on one capture session.
final class CallLiveCapture: CallCaptureHardware {
    var canRunBoth: Bool { CallCameras.canRunBoth }
    var frontTakesAnyShape: Bool { CallCameras.frontTakesAnyShape }
    var onInterruption: ((Bool) -> Void)?

    private let sources: CallByLane<LKRTCVideoSource>
    private var observers: [any NSObjectProtocol] = []

    init(sources: CallByLane<LKRTCVideoSource>) {
        self.sources = sources
        let session = CallCapturers.session
        observers = [
            (AVCaptureSession.wasInterruptedNotification, true),
            (AVCaptureSession.interruptionEndedNotification, false),
        ].map { name, isInterrupted in
            NotificationCenter.default.addObserver(forName: name, object: session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onInterruption?(isInterrupted) }
            }
        }
    }

    isolated deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func start(
        _ lane: CallCameraLane, _ capture: CallLensCapture, fps: Int,
        firstFrame: @escaping @MainActor @Sendable (Int) -> Void,
        ended: @escaping @MainActor @Sendable (_ start: Int, _ failed: Bool) -> Void
    ) -> (start: Int, device: AVCaptureDevice?)? {
        let trace = CallCameraTrace.shared
        let found = trace.step("find the camera and format", " of the \(capture.lens) camera") {
            CallCameras.camera(for: capture)
        }
        guard let (device, format) = found else { return nil }
        let (capturer, frames) = trace.step("get the capturer", " of the \(lane) lane") { CallCapturers.capturer(lane) }
        let askedAt = CACurrentMediaTime()
        // Its faces say how the person looks at the screen (`CallFaceCamera`).
        nonisolated(unsafe) let faceCamera = capture.lens == .front ? device : nil
        let faceRun = faceCamera == nil ? nil : CallFaceCamera.shared.begin()
        let start = frames.bind(
            source: sources[lane], lens: capture.lens, device: device, session: capturer.captureSession,
            onFirstFrame: firstFrame
        )
        nonisolated(unsafe) let (starting, camera, cameraFormat) = (capturer, device, format)
        let frameRate = CallCameras.frameRate(fps, in: format)
        let lens = capture.lens
        // A start with the sensor still cropped ends the app (`CallFrameShape.uncrop`), so a crop that won't go
        // fails the start instead. The capturer queues its start as a block of its own, so a stop or a crop asked
        // meanwhile would run first: a stop since leaves this start undone, the check and the start's block are
        // queued under the run's lock that a stop takes too, and a crop waits for the start to end
        // (`CallCameras.reshape`).
        LKRTCDispatcher.dispatchAsync(on: .typeCaptureSession) { @Sendable in
            guard frames.withRun({ $0.start == start }) else { return }
            guard CallFrameShape.uncrop(camera) else {
                return Self.keptCrop(lens, start, frames, ended)
            }
            frames.withRun { run in
                guard run.start == start else { return }
                starting.startCapture(
                with: camera,
                format: cameraFormat,
                fps: frameRate,
                completionHandler: { @Sendable error in
                    let took = CallCameraTrace.milliseconds(CACurrentMediaTime() - askedAt)
                    CallCameraTrace.note("the \(lens) camera's capture session started \(took) after it was asked")
                    frames.withRun { $0.startEnded(start) }
                    frames.updateConnection()
                    let failed = error != nil
                    if !failed, let faceCamera, let faceRun {
                        CallFaceCamera.shared.attach(to: starting.captureSession, device: faceCamera, run: faceRun)
                    }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { ended(start, failed) }
                    }
                }
                )
            }
        }
        return (start, device)
    }

    /// A camera whose crop wouldn't go back fails its start, which a start with the crop would end the app in.
    private nonisolated static func keptCrop(
        _ lens: CallCameraLens, _ start: Int, _ frames: CallCameraFrames,
        _ ended: @escaping @MainActor @Sendable (_ start: Int, _ failed: Bool) -> Void
    ) {
        CallCameraTrace.note("the \(lens) camera kept its crop, so it didn't start")
        frames.withRun { $0.startEnded(start) }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { ended(start, true) }
        }
    }

    func stop(_ lane: CallCameraLane) {
        guard let (capturer, frames) = CallCapturers.made[lane] else { return }
        if frames.stop() == .front {
            CallFaceCamera.shared.stop()
            CallHoldSensor.shared.faceCameraStopped()
        }
        capturer.stopCapture()
    }

    func pause(_ lane: CallCameraLane) {
        guard let frames = CallCapturers.made[lane]?.frames else { return }
        frames.withRun { $0.paused() }
        frames.updateConnection()
    }

    func resume(_ lane: CallCameraLane) {
        guard let frames = CallCapturers.made[lane]?.frames else { return }
        frames.withRun { $0.resumed() }
        frames.updateConnection()
    }

    func run(of lane: CallCameraLane) -> CallLaneRun? {
        CallCapturers.made[lane]?.frames.withRun { $0 }
    }

    func setFrameRate(_ rate: Int, of lane: CallCameraLane) {
        CallCapturers.made[lane]?.frames.setFrameRate(rate)
    }

    func after(_ delay: Duration, _ work: @escaping () -> Void) -> CallCaptureTimer {
        let task = Task {
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            work()
        }
        return CallCaptureTimer(cancel: task.cancel)
    }
}
