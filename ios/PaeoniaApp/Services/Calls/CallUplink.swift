import Foundation

/// How much this phone sends for what its upload carries, judged from each stats sample (`CallStatsSample`, about
/// every 2 s), and planned as a `CallSendPlan`.
///
/// When the upload falls to next to nothing, WebRTC keeps sending video the network can't carry, most of it
/// resent, and it crowds out the voice. In a call on cellular the partner heard almost none of the caller's voice
/// for 100 s. So the videos stop then and the voice goes lean, and a trial brings them back, because WebRTC's
/// estimate grows only with what the phone sends. A call with no video to send leans its voice alone. While the
/// partner's upload is weak, the loss the partner reports stops the video too, because that phone's download is
/// often weak as well. `scripts/call-media-probe --weak-uplink` checks it on a 40 kbps upload, and
/// `--weak-coverage` with the download held too. Whose network a pause is for goes by where a queue stands
/// (`isPartners`), and without one by what the partner says of its upload.
nonisolated struct CallUplink: Sendable {
    nonisolated enum Phase: Equatable, Sendable {
        case open
        /// No video sends, and the voice goes lean.
        case paused
        /// The upload is tried. With video, only the main video sends, at most `CallVideoLimits.uplinkTrial`, and the
        /// voice stays lean. With voice alone, the voice goes full.
        case trying
    }

    /// `CallConnectionHealth`'s "next to nothing" for video. Under it on a 100 kbps upload the caller's video
    /// crowded out its voice.
    static let floorBitsPerSecond = 150_000.0
    /// About 4 s, so one sample never pauses the video, leans the voice or starts a trial early.
    static let pauseAfterSamples = 2
    static let firstBackoffSeconds = 10.0
    /// Each failed trial doubles the wait up to this, so a weak upload pays for a trial at most twice a minute.
    static let maxBackoffSeconds = 30.0
    /// How long the upload stays open after a trial passed before the wait goes back to `firstBackoffSeconds`. A pause
    /// before then counts as the trial failing. On the phones' 100 kbps upload the full voice passed its trial and
    /// leaned again 10 to 20 s later, every 30 to 40 s, and each change cost the partner some of the voice.
    static let steadySeconds = 60.0
    /// A trial judges the third sample in which the main video sent, about 6 s in. Its first samples read an estimate
    /// WebRTC made before the main video's section came back: on the probe it read stale, or its 300 kbps start
    /// value, for 4 to 6 s. Each sample longer on a weak upload costs the voice.
    static let trialSamples = 3
    /// What the full voice needs. RED-wrapped Opus put 67 to 70 kbps on the probe's wire, headers and feedback
    /// included. With it on the probe's 40 kbps upload WebRTC's estimate read 54 kbps, and with the lean voice 38 to
    /// 41 kbps, and 59 to 73 kbps once the hold lifted. A low estimate counts only with a queue standing on the upload,
    /// because one delay spike cuts WebRTC's estimate to under the full voice on any network. The round trip alone
    /// can't tell, because the partner's phone, whose upload was free, measured the same 2 s.
    static let voiceFloorBitsPerSecond = 64_000.0
    /// What the estimate must read for the lean voice to try the full one: over the 38 to 41 kbps of the probe's
    /// weak upload, and under what the lean voice can lift it to on a free one. WebRTC never lifts its estimate far
    /// over what the phone sends, so a lean voice reads the full voice's floor only now and then.
    static let voiceTrialBitsPerSecond = 50_000.0
    /// A round trip this much over the phones' distance says a queue stands on the upload. On the probe's 40 kbps
    /// upload the round trip stayed at 1.2 to 2 s from 2 s into the hold, and fell under 1 ms the sample after the hold
    /// lifted.
    static let queuedRoundTripSeconds = 0.3
    /// The most of the connection's least round trip that counts as the phones' distance, such as between Norway and
    /// Australia. A call that starts on a weak upload has a queue in its first round trip, which more would hide.
    static let longestDistanceSeconds = 0.3
    /// Samples in a row with room for the full voice, about 10 s, before a voice trial counts as passed.
    static let clearSamples = 5
    /// The share of what this phone sends that the partner's reports count as lost, while the partner's upload is
    /// weak, at which the video stops and a trial fails, and under which a trial passes. That upload holds the
    /// reports in its queue, so the estimate and the round trip say nothing of this phone's sending then, but the
    /// loss the reports count stays true. On a phone whose download was held to 200 kbps as well as its upload, the
    /// partner's phone kept sending its video, and the held phone made up 24 to 61% of the partner's voice for 18 s
    /// (`--weak-coverage`). The same as `CallConnectionHealth`'s bad and good loss.
    static let partnerLossShare = 0.10
    static let partnerClearLossShare = 0.04
    /// Below this many packets sent since the previous sample, the loss says nothing.
    static let minPacketsForLoss = 40
    /// How long video paused for a partner that can't take it (`partnerTakesNoVideo`) waits for the partner's phone to
    /// say its upload is fine before it tries anyway. Between the phones, with the partner's download held to 250 kbps,
    /// under the 300 kbps the partner gets of each video, the free phone's trials passed on the little they sent, and
    /// its video came back every 30 to 40 s and paused again 4 to 6 s later. A weak upload alone loses none of this
    /// phone's video, so a trial passes and the video stays.
    static let partnerWaitSeconds = 120.0

    private(set) var phase = Phase.open
    /// Whether a camera or the screen has video to send, as of the newest sample.
    private(set) var sendsVideo = false
    /// Samples in a row that count toward leaving the phase, and with voice alone, clear ones in a trial.
    private var streak = 0
    private var clearStreak = 0
    /// The upload had a round trip of a queue standing on it since it was last open or a drain last started a trial.
    private var sawQueue = false
    /// The newest trial began as the queue drained, not on the backoff (`stepPausedVideo`).
    private var drainStarted = false
    /// The connection's least round trip yet, and the relay's.
    private var leastRoundTrip: Double?
    private var leastRelayRoundTrip: Double?
    /// This phone's newest round trip to the call's relay.
    private var relayRoundTrip: Double?
    /// When the phase began, by the samples' clock.
    private var since = 0.0
    private var backoff = Self.firstBackoffSeconds
    /// When the newest trial passed, until the upload stayed open `steadySeconds` after it.
    private var passedAt: Double?
    /// The previous sample, which each one's rates are measured from.
    private var last: CallStatsSample?
    /// The sample before the newest trial's main video first sent, which its loss is measured from.
    private var trialFrom: CallStatsSample?
    /// The video paused for the partner's network (`isPartners`), until a trial passes, or one fails once the partner's
    /// upload is fine.
    private(set) var isForPartner = false
    /// The partner's phone showed with the newest pause or failed trial that its download can't take this phone's
    /// video: it reported losing it, or the video paused again within `steadySeconds` of a trial that passed.
    private var partnerTakesNoVideo = false

    /// The upload has not yet proved it carries everything again, so the call does not lift the estimate.
    var isWeak: Bool {
        phase != .open
    }

    /// What the partner's phone is told of this phone's upload (`CallSignal.Message.upload`). A pause for the
    /// partner's loss says nothing of it.
    var isUploadWeak: Bool {
        isWeak && !isForPartner
    }

    /// The person's video is held back, which the call tells them and the partner.
    var pausesVideo: Bool {
        sendsVideo && isWeak
    }

    /// What this phone sends, where `main` is the video the partner watches, which a trial sends.
    func plan(main: CallVideoRole) -> CallSendPlan {
        switch phase {
        case .open: .full
        case .paused: CallSendPlan(sends: CallByRole(repeating: false), isAudioLean: true)
        case .trying where sendsVideo:
            CallSendPlan(sends: CallByRole { $0 == main }, isAudioLean: true, videoLimit: .uplinkTrial)
        case .trying: CallSendPlan(sends: CallByRole(repeating: false), isAudioLean: false)
        }
    }

    /// Adds this phone's newest sample. `sendsVideo` says whether a camera or the screen has video to send, because
    /// with sound alone the estimate tells nothing of video. `main` is the video a trial sends. `partnerUploadIsWeak`
    /// is what the partner's phone last said of its upload (`CallSignal.Message.upload`). `relayRoundTrip` is this
    /// phone's round trip to the call's relay, nil while it has none. Returns true when `phase` or `sendsVideo` changed.
    mutating func add(
        _ sample: CallStatsSample, sendsVideo: Bool, main: CallVideoRole, partnerUploadIsWeak: Bool,
        relayRoundTrip: Double? = nil
    ) -> Bool {
        let before = (phase, self.sendsVideo)
        defer { last = sample }
        // A round trip of 0 is one WebRTC has not measured yet.
        if let roundTrip = sample.roundTripSeconds, roundTrip > 0 {
            leastRoundTrip = min(leastRoundTrip ?? roundTrip, roundTrip)
        }
        self.relayRoundTrip = relayRoundTrip
        if let relayRoundTrip, relayRoundTrip > 0 {
            leastRelayRoundTrip = min(leastRelayRoundTrip ?? relayRoundTrip, relayRoundTrip)
        }
        if let passedAt, sample.seconds - passedAt >= Self.steadySeconds {
            (self.passedAt, backoff) = (nil, Self.firstBackoffSeconds)
        }
        if sendsVideo != self.sendsVideo {
            (self.sendsVideo, passedAt) = (sendsVideo, nil)
            // A trial of the other kind says nothing, and a weak upload stays weak until a trial of this kind.
            enter(phase == .open ? .open : .paused, at: sample.seconds)
        }
        if sendsVideo {
            stepVideo(sample, main: main, partnerUploadIsWeak: partnerUploadIsWeak)
        } else {
            stepVoice(sample)
        }
        return (phase, self.sendsVideo) != before
    }

    private mutating func stepVideo(_ sample: CallStatsSample, main: CallVideoRole, partnerUploadIsWeak: Bool) {
        let last = last
        // A section that stopped sending and sends again counts from zero.
        let grew = { (role: CallVideoRole) in
            guard let before = last?.video[role].sent.bytesSent else { return false }
            let after = sample.video[role].sent.bytesSent
            return after > before || (after < before && after > 0)
        }
        let estimate = sample.availableOutgoingBitsPerSecond
        switch phase {
        case .open:
            // WebRTC leaves its estimate out of the stats while its target is zero, which it holds while its pacer's
            // queue would take over 2 s to send, and for a while after the sections change, as after a trial. So the
            // new video that got out counts too. A present but low estimate counts only while a video that sent is
            // held back by it, because a video that sends little, such as in sleep mode, a still shared screen or a
            // camera iOS interrupted, keeps the estimate low on any network. The partner's weak upload holds its
            // feedback in its queue, which WebRTC takes for this phone's: on the probe a free upload's estimate went
            // missing for 4 s as the partner's upload was held, and its video paused for 16 s.
            let isOwnShort = !gotOut(CallVideoRole.allCases, sample) && estimate.map { estimate in
                estimate < Self.floorBitsPerSecond && CallVideoRole.allCases.contains { role in
                    grew(role) && sample.video[role].qualityLimitation == "bandwidth"
                }
            } ?? !partnerUploadIsWeak
            let isLostAtPartner = partnerUploadIsWeak
                && (lossAtPartner(sentFrom: last, to: sample, lostBy: sample) ?? 0) >= Self.partnerLossShare
            streak = isOwnShort || isLostAtPartner ? streak + 1 : 0
            if streak >= Self.pauseAfterSamples {
                let isSoonAfterPass = passedAt != nil
                pause(at: sample.seconds, forPartner: isPartners(sample, partnerUploadIsWeak: partnerUploadIsWeak))
                partnerTakesNoVideo = isLostAtPartner || isSoonAfterPass
            }
        case .paused:
            stepPausedVideo(sample, partnerUploadIsWeak: partnerUploadIsWeak)
        // A sample in which the main video sent nothing, such as while its camera starts, the new offer travels or a
        // shared screen stays still, says nothing of the upload, so a still screen's trial waits until it moves. A
        // trial passes on what the main video got out as well as on the estimate, which WebRTC left out of a whole
        // trial on the probe while the main video sent over 300 kbps of new video.
        case .trying:
            sawQueue = sawQueue || isQueued(sample)
            guard grew(main) else { return }
            if streak == 0 { trialFrom = last }
            streak += 1
            guard streak >= Self.trialSamples else { return }
            // While the partner's upload is weak, the trial's loss judges it whatever the estimate reads. Its reports
            // lag what it sends, so what was sent counts up to the previous sample. A trial sends too little to stand a
            // queue that says whose network it is, so once the partner's upload is fine, a failed one is this phone's.
            isForPartner = isForPartner && partnerUploadIsWeak
            let loss = partnerUploadIsWeak ? lossAtPartner(sentFrom: trialFrom, to: last, lostBy: sample) : nil
            if let loss, loss >= Self.partnerLossShare {
                fail(at: sample.seconds)
                partnerTakesNoVideo = true
            } else if (estimate ?? 0) >= Self.floorBitsPerSecond || gotOut([main], sample)
                || loss.map({ $0 < Self.partnerClearLossShare }) == true {
                pass(at: sample.seconds)
            } else {
                fail(at: sample.seconds)
                partnerTakesNoVideo = false
            }
        }
    }

    /// Paused video sends nothing, so WebRTC's estimate then says nothing of the upload: it read stale, or its start
    /// value, once the video sections went. The wait starts a trial, or the round trip falling once the queue drained.
    /// Right after the first pause the round trip can read stale and low, so it counts only after a high one. After a
    /// trial the drain started fails, the next waits for the backoff: on an upload that carries the lean voice but not
    /// the video, each trial's own queue would start the next one as it drained. A trial the backoff started still lets
    /// one drain start the next, so the video comes back soon after a hold that ends during it: on the probe's 100 kbps
    /// upload in 12 to 16 s, not 40, while those trials cost the voice at most 4% in any 2 s. A queue starts one trial:
    /// on the phones' 100 kbps upload the trials built none, and a queue from the first pause started a trial 4 s
    /// after each one the backoff started, without bringing the video back sooner.
    /// A pause for a partner that can't take the video waits instead for the partner's phone to say its upload is
    /// fine, up to `partnerWaitSeconds`.
    private mutating func stepPausedVideo(_ sample: CallStatsSample, partnerUploadIsWeak: Bool) {
        let waitsForPartner = isForPartner && partnerTakesNoVideo && partnerUploadIsWeak
        guard !waitsForPartner || sample.seconds - since >= Self.partnerWaitSeconds else { return }
        if sample.roundTripSeconds != nil {
            let drained = !isQueued(sample)
            sawQueue = sawQueue || !drained
            streak = drained && sawQueue ? streak + 1 : 0
        }
        if sample.seconds - since >= backoff {
            drainStarted = false
            enter(.trying, at: sample.seconds)
        } else if streak >= Self.pauseAfterSamples, !drainStarted {
            (sawQueue, drainStarted) = (false, true)
            enter(.trying, at: sample.seconds)
        }
    }

    /// Voice alone leans when the estimate leaves too little for it while a queue stands on the upload, and a trial on
    /// the backoff tries it full again once the estimate grew while lean. A sample without an estimate says nothing:
    /// with voice alone the probe's estimate never went missing, even on its 40 kbps upload.
    private mutating func stepVoice(_ sample: CallStatsSample) {
        guard let estimate = sample.availableOutgoingBitsPerSecond else { return }
        let isShort = estimate < Self.voiceFloorBitsPerSecond
            && isQueued(sample)
        streak = isShort ? streak + 1 : 0
        clearStreak = isShort ? 0 : clearStreak + 1
        switch phase {
        case .open:
            if streak >= Self.pauseAfterSamples { pause(at: sample.seconds) }
        case .paused:
            if estimate >= Self.voiceTrialBitsPerSecond, sample.seconds - since >= backoff {
                enter(.trying, at: sample.seconds)
            }
        case .trying:
            if streak >= Self.pauseAfterSamples {
                fail(at: sample.seconds)
            } else if clearStreak >= Self.clearSamples {
                pass(at: sample.seconds)
            }
        }
    }

    /// Whether `roles` sent at least `floorBitsPerSecond` of new video since the previous sample, with no sign it was
    /// lost: no queue standing on the upload, and resends under a tenth of what they sent. As the probe's hold began,
    /// the cameras sent over 1 Mbps into the 40 kbps upload and resent 40 to 95% of it, while the round trip read under
    /// 1 ms for up to 6 s. Video that got through after a trial resent none.
    private func gotOut(_ roles: [CallVideoRole], _ sample: CallStatsSample) -> Bool {
        guard let last, !isQueued(sample) else { return false }
        // A section that stopped sending and sends again counts from zero.
        let growth = { (before: Int, after: Int) in after >= before ? after - before : after }
        let (sent, resent) = roles.reduce((0, 0)) { total, role in
            let (before, after) = (last.video[role], sample.video[role])
            return (
                total.0 + growth(before.sent.bytesSent, after.sent.bytesSent),
                total.1 + growth(before.bytesResent, after.bytesResent)
            )
        }
        let newBitsPerSecond = Double(sent - resent) * 8 / max(sample.seconds - last.seconds, 0.001)
        return newBitsPerSecond >= Self.floorBitsPerSecond && resent * 10 < sent
    }

    /// The share of the packets this phone sent from `from` to `to` that the partner's reports, by `sample`, count as
    /// lost, nil when it sent too few to tell or a section's counters started again. The reports lag what it sends by
    /// up to their interval.
    private func lossAtPartner(
        sentFrom from: CallStatsSample?, to: CallStatsSample?, lostBy sample: CallStatsSample
    ) -> Double? {
        guard let from, let to else { return nil }
        let packets = { (sample: CallStatsSample) in
            CallVideoRole.allCases.reduce(sample.audio.packetsSent) { $0 + sample.video[$1].sent.packetsSent }
        }
        let (sent, lost) = (packets(to) - packets(from), sample.packetsLostAtPartner - from.packetsLostAtPartner)
        guard sent >= Self.minPacketsForLoss, lost >= 0 else { return nil }
        return Double(lost) / Double(sent)
    }

    private func isQueued(_ sample: CallStatsSample) -> Bool {
        Self.isQueued(sample.roundTripSeconds, least: leastRoundTrip)
    }

    /// Whether the video pauses for the partner's network. The call's round trip alone can't tell
    /// whose network holds a queue: with one phone's upload and download held by Network Link Conditioner, the other
    /// phone's video paused first, and its phone said its own upload was weak. The round trip to the relay crosses only
    /// this phone's network, so a queue on it is this phone's, and a queue on the call's but not on it the partner's.
    /// Without a queue, as when WebRTC's estimate kept up with an upload that slowly fell, a pause while the partner's
    /// upload is weak is the partner's.
    private func isPartners(_ sample: CallStatsSample, partnerUploadIsWeak: Bool) -> Bool {
        if Self.isQueued(relayRoundTrip, least: leastRelayRoundTrip) { return false }
        return relayRoundTrip != nil && isQueued(sample) || partnerUploadIsWeak
    }

    private static func isQueued(_ roundTrip: Double?, least: Double?) -> Bool {
        guard let roundTrip else { return false }
        let distance = min(least ?? 0, longestDistanceSeconds)
        return roundTrip - distance >= queuedRoundTripSeconds
    }

    private mutating func pass(at seconds: Double) {
        enter(.open, at: seconds)
        passedAt = seconds
        (sawQueue, drainStarted, isForPartner) = (false, false, false)
    }

    private mutating func pause(at seconds: Double, forPartner: Bool = false) {
        isForPartner = forPartner
        if passedAt != nil {
            (passedAt, backoff) = (nil, min(backoff * 2, Self.maxBackoffSeconds))
        }
        enter(.paused, at: seconds)
    }

    private mutating func fail(at seconds: Double) {
        enter(.paused, at: seconds)
        backoff = min(backoff * 2, Self.maxBackoffSeconds)
    }

    private mutating func enter(_ phase: Phase, at seconds: Double) {
        self.phase = phase
        since = seconds
        streak = 0
        clearStreak = 0
    }
}

/// What this phone sends, from its upload (`CallUplink.plan`). Each phone applies its own: a video section that does
/// not send only receives, which takes a new offer, and lean audio is Opus without RED, at most
/// `CallCodecs.leanAudioBitsPerSecond`.
nonisolated struct CallSendPlan: Equatable, Sendable {
    /// Whether each video's section sends. A paused video kept answering the partner's requests for lost packets
    /// from its history, 12 to 100 kbps on the probe's 40 kbps upload, until its section stopped sending.
    var sends: CallByRole<Bool>
    var isAudioLean: Bool
    /// The most a video sends, over its own limits, during a trial.
    var videoLimit: CallVideoLimits?

    static let full = Self(sends: CallByRole(repeating: true), isAudioLean: false)
}

nonisolated extension CallByRole {
    init(_ value: (CallVideoRole) -> Value) {
        self.init(cameras: CallByLane { value(.camera($0)) }, screen: value(.screen))
    }
}
