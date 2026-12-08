import Foundation
@preconcurrency import LiveKitWebRTC

/// Pauses this phone's video while its upload is too weak to carry it (`CallUplink`): every video sender, the
/// cameras' and the screen's, stops sending. The partner hears the cameras as paused, and this person sees why.
extension CallMediaSession {
    /// A camera iOS interrupted sends nothing, so it is no video to judge the upload by.
    func checkUplink(_ sample: CallStatsSample) {
        let sendsVideo = (cameraPlan.mode != nil && !cameras.isInterrupted) || screen.isSharing
        if uplink.add(sample, sendsVideo: sendsVideo, main: mainVideo) {
            let estimate = sample.availableOutgoingBitsPerSecond.map { "\(Int($0 / 1_000)) kbps" } ?? "none"
            CallStatsLog.note("video \(uplink.phase) for the upload, estimate \(estimate)")
            applyUplink()
        } else if uplink.phase == .trying {
            // The main video can change during a trial, such as when a share ends.
            applyUplink()
        }
    }

    /// A new connection judges its upload afresh.
    func resetUplink() {
        guard uplink != CallUplink() else { return }
        uplink = CallUplink()
        applyUplink()
    }

    /// The shared screen while one sends, else the main camera.
    private var mainVideo: CallVideoRole {
        screen.isSharing ? .screen : .camera(cameras.sending.main)
    }

    private func applyUplink() {
        let (connection, uplink, main) = (peerConnection, uplink, mainVideo)
        CallSenders.change("the videos' sending for the upload") {
            for (role, transceiver) in CallVideoSections(connection.transceivers)?.transceivers ?? [:] {
                CallCodecs.setVideoActive(transceiver.sender, uplink.sends(role, main: main))
            }
        }
        cameras.isPausedByUplink = uplink.isWeak
        onWeakUpload?(uplink.isWeak)
    }
}
