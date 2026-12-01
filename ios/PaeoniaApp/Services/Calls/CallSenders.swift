import Foundation
import QuartzCore

/// Changes to WebRTC's senders and its bandwidth estimate during a call. Each blocks its thread until
/// WebRTC's signaling thread, and for limits its worker thread, has made it, and a flip to both cameras made
/// up to ten of them on the main thread while the stage spun and the encoder took on a second camera. They
/// run here instead, one after another in the order asked.
nonisolated enum CallSenders {
    private static let queue = DispatchQueue(label: "no.paeonia.app.call-senders", qos: .userInitiated)
    private static let loggedChange: CFTimeInterval = 0.004

    static func change(_ what: String, _ body: @escaping @Sendable () -> Void) {
        queue.async {
            let start = CACurrentMediaTime()
            body()
            let took = CACurrentMediaTime() - start
            if took >= loggedChange {
                CallCameraTrace.note("\(what) took \(CallCameraTrace.milliseconds(took)) on the senders' queue")
            }
        }
    }
}
