import CoreVideo
import ImageIO
@preconcurrency import LiveKitWebRTC
import QuartzCore
import Vision

/// Logs in `CallStats` how far the face in the front camera's picture leans, as the partner sees it, next to
/// the hold the frames are turned by. It asks whether the camera could tell which way up the person is where
/// gravity can't, such as lying on their side in bed with the phone upright. It only logs. One frame every
/// 2 seconds, on a queue of its own, so the capture thread never waits.
nonisolated final class CallFaceRoll: @unchecked Sendable {
    private static let interval: CFTimeInterval = 2
    private static let queue = DispatchQueue(label: "no.paeonia.calls.face-roll", qos: .utility)

    private let lock = NSLock()
    private var lastAt: CFTimeInterval = 0
    private var isMeasuring = false

    /// Measures `frame` if the last measure is 2 seconds old and done. `rotation` is the turn the frame is
    /// sent with, and `hold` how the phone is held.
    func offer(_ frame: LKRTCVideoFrame, rotation: LKRTCVideoRotation, hold: CallHold) {
        let now = CACurrentMediaTime()
        guard let buffer = (frame.buffer as? LKRTCCVPixelBuffer)?.pixelBuffer,
              lock.withLock({
                  guard !isMeasuring, now - lastAt >= Self.interval else { return false }
                  (isMeasuring, lastAt) = (true, now)
                  return true
              })
        else { return }
        nonisolated(unsafe) let pixels = buffer
        Self.queue.async {
            let line = Self.measure(pixels, rotation: rotation, hold: hold)
            self.lock.withLock { self.isMeasuring = false }
            DispatchQueue.main.async { MainActor.assumeIsolated { CallStatsLog.note(line) } }
        }
    }

    private static func measure(_ buffer: CVPixelBuffer, rotation: LKRTCVideoRotation, hold: CallHold) -> String {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation(rotation))
        let size = "\(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer))"
        let found = (try? handler.perform([request])) != nil ? request.results ?? [] : []
        let face = found.max { $0.boundingBox.width < $1.boundingBox.width }
        let roll = face?.roll.map { "\(Int(($0.doubleValue * 180 / .pi).rounded()))°" } ?? "none"
        return "face roll \(roll) of \(found.count) faces in the sent \(size) frame turned \(rotation.rawValue)"
            + ", hold \(hold), gravity \(CallHoldSensor.gravityHold.map { "\($0)" } ?? "unknown")"
    }

    /// The orientation that stands the frame upright, as the partner's phone turns it.
    private static func orientation(_ rotation: LKRTCVideoRotation) -> CGImagePropertyOrientation {
        switch rotation {
        case ._90: .right
        case ._180: .down
        case ._270: .left
        default: .up
        }
    }
}
