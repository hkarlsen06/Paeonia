import Foundation
@preconcurrency import LiveKitWebRTC

/// Sends what this phone's upload carries (`CallUplink`, `CallSendPlan`). A video section that stops sending takes
/// a new offer, which only the caller makes, so the answering phone asks for one (`CallSignal.Message.renegotiate`).
/// The partner hears the cameras as paused, and this person sees why.
extension CallMediaSession {
    /// A camera iOS interrupted sends nothing, so it is no video to judge the upload by.
    func checkUplink(_ sample: CallStatsSample) {
        let sendsVideo = (cameraPlan.mode != nil && !cameras.isInterrupted) || screen.isSharing
        let toRelay = relayRoundTrip
        if uplink.add(
            sample, sendsVideo: sendsVideo, main: mainVideo, partnerUploadIsWeak: partnerUploadIsWeak,
            relayRoundTrip: toRelay
        ) {
            let estimate = sample.availableOutgoingBitsPerSecond.map { "\(Int($0 / 1_000)) kbps" } ?? "none"
            let ms = { (seconds: Double?) in seconds.map { "\(Int($0 * 1_000)) ms" } ?? "none" }
            CallStatsLog.note("""
                upload \(uplink.phase)\(uplink.isForPartner ? " for the partner" : "") with \
                \(sendsVideo ? "video" : "voice alone"), estimate \(estimate), round trip \(ms(sample.roundTripSeconds)), \
                to the relay \(ms(toRelay))
                """)
        }
        // The main video can change during a trial, such as when a share ends.
        applyUplink()
    }

    /// The other phone's new connection, from another device or its app started again, says again what its upload is
    /// and whether its build offers when asked. Its `upload` comes after the answer that started the connection.
    func forgetPartnersUpload() {
        partnerKnowsRenegotiate = false
        guard partnerUploadIsWeak else { return }
        partnerUploadIsWeak = false
        applyVideo()
    }

    /// A new connection judges its upload afresh.
    func resetUplink() {
        uplink = CallUplink()
        applyUplink()
    }

    /// The shared screen while one sends, else the main camera.
    private var mainVideo: CallVideoRole {
        screen.isSharing ? .screen : .camera(cameras.sending.main)
    }

    private func applyUplink() {
        cameras.isPausedByUplink = uplink.pausesVideo
        // A pause for the partner's loss may come from either phone's network.
        onVideoPaused?(uplink.pausesVideo ? (uplink.isForPartner ? .partners : .mine) : nil)
        let plan = uplink.plan(main: mainVideo)
        guard plan != sendPlan else { return }
        let limitChanged = plan.videoLimit != sendPlan.videoLimit
        sendPlan = plan
        CallStatsLog.note("this phone sends \(plan.line)")
        // A trial's cap comes before its video sends.
        if limitChanged {
            applyVideo()
        }
        setSendPlan()
        negotiatePlan()
    }

    /// Sets this connection's video sections and audio cap to `sendPlan`. The sections change with the next offer
    /// and answer. An answering phone keeps its sections sending until it knows the caller offers when asked: a 1.0
    /// caller's restart offer would leave them receive-only for the rest of the call. Their encodings stop meanwhile.
    func setSendPlan() {
        let (connection, plan) = (peerConnection, sendPlan)
        let sections = CallVideoSections(connection.transceivers)
        if let sections {
            CallCodecs.setDirections(sections, role == .offerer || partnerKnowsRenegotiate ? plan : .full)
        }
        CallSenders.change("the videos' sending and the audio's cap for the upload") {
            if let sections {
                CallCodecs.setVideoActive(sections, plan)
            }
            guard let audio = connection.transceivers.first(where: { $0.mediaType == .audio }) else { return }
            CallCodecs.capAudio(audio.sender, isLean: plan.isAudioLean)
        }
    }

    /// Gets an offer that carries `sendPlan` and the voices' codecs, when the connection's last one did not. A
    /// connection that is down waits for the offer that restarts its path, which carries them too.
    func negotiatePlan() {
        guard isConnected else { return }
        switch role {
        case .offerer:
            offerIfPlanChanged()
        case .answerer:
            if partnerKnowsRenegotiate, isAskPending || needsOffer || askedLeanAudio != sendPlan.isAudioLean {
                askForOffer()
            }
        }
    }

    func offerIfPlanChanged() {
        guard isConnected, sectionsDifferFromPlan() || offeredRED != offersRED else { return }
        queueOffer(.update)
    }

    private func askForOffer() {
        (askedLeanAudio, isAskPending) = (sendPlan.isAudioLean, true)
        CallStatsLog.note("asks the caller for an offer, \(sendPlan.isAudioLean ? "with" : "without") lean audio")
        send(.renegotiate(leanAudio: sendPlan.isAudioLean))
    }

    /// RED doubles the voice's bits, so the caller leaves it out while either phone's voice is lean.
    private var offersRED: Bool {
        !sendPlan.isAudioLean && !partnerWantsLeanAudio
    }

    /// Sets the connection to `sendPlan` and its audio codecs for an offer, and returns whether they list RED.
    func prepareOffer() -> Bool {
        setSendPlan()
        let withRED = offersRED
        if let audio = peerConnection.transceivers.first(where: { $0.mediaType == .audio }) {
            CallCodecs.preferAudio(audio, factory: CallMediaFactory.shared, withRED: withRED)
        }
        return withRED
    }

    /// The answering phone's sections differ from `sendPlan`, or the caller's RED from what the voices allow: none
    /// while this voice is lean, and RED while neither phone's can be, as far as this phone knows. A caller that paused
    /// for this phone's loss leans without saying its upload is weak, and answers the ask with an offer without RED.
    var needsOffer: Bool {
        guard let offer = peerConnection.remoteDescription else { return sectionsDifferFromPlan() }
        let listsRED = CallSDP.listsRED(offer.sdp)
        let wantsRED = !sendPlan.isAudioLean && !partnerUploadIsWeak
        return sectionsDifferFromPlan() || (sendPlan.isAudioLean && listsRED) || (wantsRED && !listsRED)
    }

    /// Whether a video section sends or not other than `sendPlan` says, by the newest offer and answer.
    private func sectionsDifferFromPlan() -> Bool {
        guard let sections = CallVideoSections(peerConnection.transceivers) else { return false }
        return sections.transceivers.contains { role, transceiver in
            var current = LKRTCRtpTransceiverDirection.inactive
            guard transceiver.currentDirection(&current) else { return false }
            return (current == .sendRecv || current == .sendOnly) != sendPlan.sends[role]
        }
    }
}

extension CallSendPlan {
    /// For `CallStatsLog`: the video roles that send, and the audio.
    var line: String {
        let videos = CallVideoRole.allCases.filter { sends[$0] }.map(\.reportKey)
        let video = videos.isEmpty ? "no video" : videos.joined(separator: ", ")
        return "\(video) and \(isAudioLean ? "lean" : "full") audio"
    }
}
