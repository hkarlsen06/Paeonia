import Foundation

/// Which of this phone's videos may send, judged from each stats sample (`CallStatsSample`, about every 2 s).
///
/// When the upload falls to next to nothing, WebRTC keeps sending video the network can't carry, most of it
/// resent, and it crowds out the voice. In a call on cellular the partner heard almost none of the caller's voice
/// for 100 s. So the videos pause then, and a trial brings them back, because the estimate grows only with what
/// the phone sends and WebRTC does not probe the network while nothing sends. `scripts/call-media-probe
/// --weak-uplink` checks it on a 100 kbps upload.
nonisolated struct CallUplink: Equatable, Sendable {
    nonisolated enum Phase: Equatable, Sendable {
        case open
        /// No video sends.
        case paused
        /// Only the main video sends, at whatever WebRTC allows, to find whether the upload recovered. A trial of
        /// both cameras on a 100 kbps upload had the partner's phone make up a third of the caller's voice for
        /// 6 s, and of the main camera alone at most 14% for 2 s.
        case trying
    }

    /// `CallConnectionHealth`'s "next to nothing" for video. Under it on a 100 kbps upload the caller's video
    /// crowded out its voice.
    static let floorBitsPerSecond = 150_000.0
    /// About 4 s, so one low sample never pauses the video. Paused 6 s into a 100 kbps upload, the caller's voice
    /// reached the partner whole from 10 s in.
    static let pauseAfterSamples = 2
    static let firstBackoffSeconds = 10.0
    /// Each failed trial doubles the wait up to this, so a weak upload pays for a trial at most twice a minute.
    static let maxBackoffSeconds = 30.0
    /// About 6 s.
    static let trialSamples = 3

    private(set) var phase = Phase.open
    /// Samples in the phase so far.
    private var samples = 0
    /// When the phase began, by the samples' clock.
    private var since = 0.0
    private var backoff = Self.firstBackoffSeconds
    /// Each video's bytes sent at the previous sample.
    private var lastSent: CallByRole<Int>?

    /// The upload has not yet proved it carries video again, so the call says the video is paused and does not
    /// lift the estimate.
    var isWeak: Bool {
        phase != .open
    }

    /// Whether the video of `role` may send, where `main` is the one the partner watches.
    func sends(_ role: CallVideoRole, main: CallVideoRole) -> Bool {
        switch phase {
        case .open: true
        case .paused: false
        case .trying: role == main
        }
    }

    /// Adds this phone's newest sample. `sendsVideo` says whether a camera or the screen has video to send, because
    /// with sound alone the estimate stays low whatever the network. A phone with no video to send has nothing to
    /// pause. `main` is the video a trial sends. Returns true when `phase` changed.
    mutating func add(_ sample: CallStatsSample, sendsVideo: Bool, main: CallVideoRole) -> Bool {
        let before = phase
        let sent = CallByRole(
            cameras: sample.video.cameras.map(\.sent.bytesSent), screen: sample.video.screen.sent.bytesSent)
        defer { lastSent = sent }
        guard sendsVideo else {
            self = Self()
            return phase != before
        }
        let last = lastSent
        let grew = { (role: CallVideoRole) in sent[role] > (last?[role] ?? .max) }
        let estimate = sample.availableOutgoingBitsPerSecond
        // WebRTC leaves its estimate out of the stats while its target is zero, which it holds while its pacer's
        // queue would take over 2 s to send. In the probe the estimate went missing 4 s into the weak upload and
        // stayed missing until the backlog cleared. A present but low estimate counts only while a video that
        // sent is held back by it, because a video that sends little, such as in sleep mode, a still shared
        // screen or a camera iOS interrupted, keeps the estimate low on any network.
        let isShort = estimate.map { estimate in
            estimate < Self.floorBitsPerSecond && CallVideoRole.allCases.contains { role in
                grew(role) && sample.video[role].qualityLimitation == "bandwidth"
            }
        } ?? true
        step(isShort: isShort, isOverFloor: (estimate ?? 0) >= Self.floorBitsPerSecond, mainSent: grew(main),
             at: sample.seconds)
        return phase != before
    }

    private mutating func step(isShort: Bool, isOverFloor: Bool, mainSent: Bool, at seconds: Double) {
        switch phase {
        case .open where !isShort:
            samples = 0
        case .open:
            samples += 1
            if samples >= Self.pauseAfterSamples { enter(.paused, at: seconds) }
        // Paused video still resends what the partner missed, and after a weak spot that backlog took 20 s to clear
        // in the probe. The estimate grows with it, so one that reaches the floor needs no wait.
        case .paused where isOverFloor || seconds - since >= backoff:
            enter(.trying, at: seconds)
        case .trying where isOverFloor:
            enter(.open, at: seconds)
            backoff = Self.firstBackoffSeconds
        // A sample in which the main video sent nothing, such as while its camera starts, says nothing of the
        // upload.
        case .trying where mainSent:
            samples += 1
            if samples >= Self.trialSamples {
                enter(.paused, at: seconds)
                backoff = min(backoff * 2, Self.maxBackoffSeconds)
            }
        case .paused, .trying:
            break
        }
    }

    private mutating func enter(_ phase: Phase, at seconds: Double) {
        self.phase = phase
        since = seconds
        samples = 0
    }
}
