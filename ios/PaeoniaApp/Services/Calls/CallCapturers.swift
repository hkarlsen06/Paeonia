import AVFoundation
@preconcurrency import LiveKitWebRTC

/// The app's two camera capturers, one per lane. LiveKit runs every capturer on one shared
/// multi-camera session and never removes the output a new capturer adds to it, so the app makes no
/// others (spike, 2026-11-30). A phone that can run both makes both with the first, before the session
/// runs: a capturer's init sets the session's preset and adds its output on the calling thread with no
/// `beginConfiguration`, which on the running session reconfigured it there, on the main thread and
/// under the other camera, at the first flip to both cameras.
enum CallCapturers {
    static var made = CallByLane<(capturer: LKRTCCameraVideoCapturer, frames: CallCameraFrames)?>(repeating: nil)

    static var session: AVCaptureSession {
        capturer(.first).capturer.captureSession
    }

    static func capturer(_ lane: CallCameraLane) -> (capturer: LKRTCCameraVideoCapturer, frames: CallCameraFrames) {
        if let made = made[lane] { return made }
        for other in CallCameraLane.allCases where other != lane && CallCameras.canRunBoth && made[other] == nil {
            made[other] = make()
        }
        let made = make()
        self.made[lane] = made
        return made
    }

    private static func make() -> (capturer: LKRTCCameraVideoCapturer, frames: CallCameraFrames) {
        let frames = CallCameraFrames()
        let capturer = LKRTCCameraVideoCapturer(delegate: frames)
        // Keeps the cameras sending while the partner's video plays in Picture in Picture.
        let session = capturer.captureSession
        if session.isMultitaskingCameraAccessSupported, !session.isMultitaskingCameraAccessEnabled {
            session.isMultitaskingCameraAccessEnabled = true
        }
        return (capturer, frames)
    }
}
