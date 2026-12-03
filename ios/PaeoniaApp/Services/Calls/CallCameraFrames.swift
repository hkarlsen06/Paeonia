import AVFoundation
@preconcurrency import LiveKitWebRTC
import QuartzCore
import Synchronization

/// Hands one lane's whole frames to its video source, turned the way the phone is held (`CallHold`).
/// Every view shows the same crop of them (`CallCameraCrop`). It belongs to its capturer for the app's
/// life, and each call binds its own source.
nonisolated final class CallCameraFrames: NSObject, LKRTCVideoCapturerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var source: LKRTCVideoSource?
    private var lens = CallCameraLens.front
    private var device: AVCaptureDevice?
    private var session: AVCaptureSession?
    private var run = CallLaneRun()
    /// The frame rate the call asks for, which a start reads when it queues its block (`withRunAndRate`).
    private var rate = 30
    private var onFirstFrame: (@MainActor @Sendable (Int) -> Void)?
    /// When the last frame came, to log a gap such as the one another camera's start or stop causes.
    private var lastFrameAt: CFTimeInterval?
    private static let loggedGap: CFTimeInterval = 0.1
    /// The size of the last frame, to log when the square front camera's crop changes it (`CallFrameShape`).
    private var lastSize: (width: Int32, height: Int32)?
    /// Since when the front camera's frames have had another shape than its crop asks (`CallFrameShape.asked`), and
    /// that shape.
    private var cropMissed: (since: CFTimeInterval, asked: CGFloat)?

    /// Starts the lane on `source`. Returns the start, which `onFirstFrame` hears of by its
    /// generation (`CallLaneRun`).
    func bind(
        source: LKRTCVideoSource, lens: CallCameraLens, device: AVCaptureDevice, session: AVCaptureSession, rate: Int,
        onFirstFrame: @escaping @MainActor @Sendable (Int) -> Void
    ) -> Int {
        lock.withLock {
            self.source = source
            self.lens = lens
            self.device = device
            self.session = session
            self.rate = rate
            self.onFirstFrame = onFirstFrame
            lastFrameAt = nil
            lastSize = nil
            cropMissed = nil
            return run.started()
        }
    }

    /// The lane's camera stopped. Frames still on their way go nowhere, and the call's source is let go.
    /// Returns the camera that ran.
    func stop() -> CallCameraLens {
        lock.withLock {
            run.stopped()
            source = nil
            onFirstFrame = nil
            return lens
        }
    }

    func withRun<Result>(_ body: (inout CallLaneRun) -> Result) -> Result {
        lock.withLock { body(&run) }
    }

    /// The run and the newest frame rate, under the lock `setFrameRate` takes, so a start that queues its block in
    /// `body` either has a newer rate or queues ahead of its lock.
    func withRunAndRate<Result>(_ body: (inout CallLaneRun, Int) -> Result) -> Result {
        lock.withLock { body(&run, rate) }
    }

    /// Turns the camera's connection on or off as the run says, which pauses the camera without a
    /// stop. On LiveKit's capture session queue, where the capturer's start makes the connection,
    /// so a pause before the start ends still lands on it, and the newest change lands last.
    func updateConnection() {
        LKRTCDispatcher.dispatchAsync(on: .typeCaptureSession) { @Sendable in
            let (device, session, isEnabled) = self.lock.withLock { (self.device, self.session, self.run.isEnabled) }
            guard let device, let session else { return }
            // The camera's video, not its faces (`CallFaceCamera`).
            let connection = session.connections.first { connection in
                connection.output is AVCaptureVideoDataOutput
                    && connection.inputPorts.contains { ($0.input as? AVCaptureDeviceInput)?.device === device }
            }
            if let connection, connection.isEnabled != isEnabled {
                connection.isEnabled = isEnabled
            }
        }
    }

    /// Caps the camera's frame rate on LiveKit's capture session queue, behind the capturer's starts,
    /// which set a rate of their own.
    func setFrameRate(_ rate: Int) {
        lock.withLock { self.rate = rate }
        LKRTCDispatcher.dispatchAsync(on: .typeCaptureSession) { @Sendable in
            guard let device = self.lock.withLock({ self.device }) else { return }
            CallCameras.lockFrameRate(device, rate)
        }
    }

    func capturer(_ capturer: LKRTCVideoCapturer, didCapture frame: LKRTCVideoFrame) {
        let now = CACurrentMediaTime()
        let size = (width: frame.width, height: frame.height)
        let asked = CallFrameShape.asked.withLock { $0 }
        let taken: Taken? = lock.withLock {
            // Before anything counts it as the camera's first frame, which shows the camera as on.
            guard isInAskedShape(size, asked, at: now) else { return nil }
            defer { (lastFrameAt, lastSize) = (now, size) }
            return Taken(source: source, lens: lens, first: run.frameArrived().flatMap { generation in
                onFirstFrame.map { ($0, generation) }
            }, gap: lastFrameAt.map { now - $0 }, previousSize: lastSize)
        }
        guard let taken else { return }
        let (source, lens, first, gap, previousSize) = (taken.source, taken.lens, taken.first, taken.gap, taken.previousSize)
        if let gap, gap >= Self.loggedGap {
            CallCameraTrace.note("the \(lens) camera's frames stopped for \(CallCameraTrace.milliseconds(gap))")
        }
        if let previousSize, previousSize != size {
            CallCameraTrace.note(
                "the \(lens) camera's frames went from \(previousSize.width)x\(previousSize.height)"
                    + " to \(size.width)x\(size.height)")
        }
        guard let source else { return }
        if let (report, generation) = first {
            // Queued before the frame's own trip to the main thread, so the viewfinder knows the new
            // camera runs by the time it gets the frame.
            DispatchQueue.main.async { MainActor.assumeIsolated { report(generation) } }
        }
        let hold = CallHoldSensor.hold(for: lens)
        let rotation = hold.cameraRotation(lens)
        source.capturer(capturer, didCapture: frame.rotation == rotation ? frame : LKRTCVideoFrame(
            buffer: frame.buffer, rotation: rotation, timeStampNs: frame.timeStampNs))
    }

    /// What a frame read under the lock.
    private struct Taken {
        let source: LKRTCVideoSource?
        let lens: CallCameraLens
        let first: (@MainActor @Sendable (Int) -> Void, Int)?
        let gap: CFTimeInterval?
        let previousSize: (width: Int32, height: Int32)?
    }

    /// A front frame from before its crop landed, such as just after a turn or a start, waits for the crop, at
    /// most `CallFrameShape.cropWait`, so the partner never lays out for a shape that is gone 100 ms later. Frames
    /// before the start ends are the camera before it, such as the back camera at a flip, and go on. Under `lock`.
    private func isInAskedShape(
        _ size: (width: Int32, height: Int32), _ asked: CGFloat?, at now: CFTimeInterval
    ) -> Bool {
        guard lens == .front, run.hasStartEnded, let asked, size.height > 0, size.width > 0,
              abs(log(CGFloat(size.width) / CGFloat(size.height) / asked)) >= 0.03
        else {
            cropMissed = nil
            return true
        }
        if cropMissed?.asked != asked {
            cropMissed = (now, asked)
        }
        return now - (cropMissed?.since ?? now) >= CallFrameShape.cropWait
    }
}
