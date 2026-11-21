import Foundation
import Synchronization

/// Counts the video encoders' trouble in WebRTC's own log, for the whole call. The lines come
/// from VideoToolbox's encoders in webrtc-sdk m150 (`RTCVideoEncoderH265.mm` and
/// `RTCVideoEncoderH264.mm`). WebRTC calls the handler on the thread that logs, which can be the
/// encoder's, so it only compares and adds.
nonisolated final class CallEncoderTrouble: Sendable {
    private let resets = Atomic(0)
    private let failedFrames = Atomic(0)
    private let droppedFrames = Atomic(0)

    var counts: CallStatsSample.EncoderTrouble {
        CallStatsSample.EncoderTrouble(
            resets: resets.load(ordering: .relaxed),
            failedFrames: failedFrames.load(ordering: .relaxed),
            droppedFrames: droppedFrames.load(ordering: .relaxed)
        )
    }

    /// Made here, outside the main actor, so WebRTC's threads may call it.
    var countHandler: @Sendable (String) -> Void {
        { [self] message in count(message) }
    }

    private func count(_ message: String) {
        // WebRTC's own encoder wrapper logs "Failed to encode frame. Error code:" for the same
        // failure, so only VideoToolbox's wording counts.
        if message.contains("Resetting compression session") || message.contains("Invalid compression session") {
            resets.add(1, ordering: .relaxed)
        } else if message.contains("Failed to encode frame with code") || message.contains("h265 encode failed")
            || message.contains("H264 encode failed") {
            failedFrames.add(1, ordering: .relaxed)
        } else if message.contains("dropped a frame") || message.contains("H264 encode dropped frame") {
            droppedFrames.add(1, ordering: .relaxed)
        }
    }
}
