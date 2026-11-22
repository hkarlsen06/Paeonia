import AVFoundation
import Synchronization

/// The app's resting audio session. `.ambient` mixes with other apps' audio and follows
/// the silent switch, so nothing Paeonia plays pauses the person's music or podcast.
/// Voice notes switch the session while they record or play, ducking other audio
/// instead of stopping it, and come back here when they finish.
///
/// A call owns the session while it runs. The system activates it for the call, so the
/// pairing celebration and voice notes check `isCallActive` and leave it alone. Game sounds
/// play inside the call's own engine then (`GameSoundPlayer`) and check `isCallActive` to stay
/// silent while the call has no engine, such as while it rings.
nonisolated enum PaeoniaAudioSession {
    private static let callActive = Mutex(false)

    /// True from the moment a call starts or rings until it is gone. Readable from any thread.
    static var isCallActive: Bool {
        callActive.withLock { $0 }
    }

    /// Posted on the caller's thread, which is the main thread, right before a call takes the
    /// session. A recorder stops and keeps its take as a draft, so the call gets the microphone.
    static let callWillTakeAudio = Notification.Name("no.paeonia.app.callWillTakeAudio")

    /// Only the call engine sets this.
    static func setCallActive(_ isActive: Bool) {
        let began = callActive.withLock { active in
            defer { active = isActive }
            return isActive && !active
        }
        if began {
            NotificationCenter.default.post(name: callWillTakeAudio, object: nil)
        }
    }

    static func useAmbient() {
        guard !isCallActive else { return }
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
    }
}
