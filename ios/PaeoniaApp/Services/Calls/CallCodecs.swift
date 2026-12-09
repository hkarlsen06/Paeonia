import Foundation
@preconcurrency import LiveKitWebRTC

/// How a call compresses its audio and video. `scripts/call-media-probe` checks each choice
/// on two connections in one Mac process.
nonisolated enum CallCodecs {
    /// WebRTC's field trials, set before the factory starts (`LKRTCPeerConnectionFactory.configureFieldTrials`).
    ///
    /// `WebRTC-Pacer-DrainQueue/Disabled/`: by default the pacer raises its rate without a ceiling to empty
    /// its queue within 2 s. On a starved upload it blasts the backlog, most of it is lost, the partner asks
    /// for it again, and the resends refill the queue. On a 100 kbps upload in `call-media-probe
    /// --weak-uplink` the caller sent 4.8 times what the network carried and the partner's phone made up 52%
    /// of the caller's voice. Without the drain it sent 1.1 times and made up 13%.
    static let fieldTrials = "WebRTC-Pacer-DrainQueue/Disabled/"

    /// Prefers RED-wrapped Opus for audio and sets the video's limits. Call it for each
    /// transceiver before the offer or answer that first carries it.
    static func configure(_ transceiver: LKRTCRtpTransceiver, factory: LKRTCPeerConnectionFactory) {
        switch transceiver.mediaType {
        case .audio:
            preferAudio(transceiver, factory: factory, withRED: true)
        case .video:
            limitVideo(transceiver.sender, to: CallVideoLimits())
        default:
            break
        }
    }

    /// RED repeats the previous audio frame in each packet, so one lost packet loses no sound, at twice the bits. Both
    /// phones send what the offer lists first, whatever the answer prefers, so the caller leaves RED out of its offer
    /// when either phone's voice goes lean (`CallSendPlan`).
    static func preferAudio(_ transceiver: LKRTCRtpTransceiver, factory: LKRTCPeerConnectionFactory, withRED: Bool) {
        let codecs = factory.rtpReceiverCapabilities(forKind: kLKRTCMediaStreamTrackKindAudio).codecs
        let first = withRED ? ["red", "opus"] : ["opus"]
        let preferred = first.flatMap { name in codecs.filter { $0.name.lowercased() == name } }
            + codecs.filter { !["red", "opus"].contains($0.name.lowercased()) }
        try? transceiver.setCodecPreferences(preferred, error: ())
    }

    /// The most lean audio sends. Plain Opus at this cap put about 12 kbps of audio, 35 to 40 kbps with the packets'
    /// headers and feedback, on the probe's 40 kbps upload, where RED-wrapped Opus put 43 kbps of audio and the
    /// partner's phone made up a quarter of the voice.
    static let leanAudioBitsPerSecond = 16_000

    /// Caps this phone's audio while its voice is lean, and lifts the cap after. Opus follows the cap without a new
    /// offer.
    static func capAudio(_ sender: LKRTCRtpSender, isLean: Bool) {
        let parameters = sender.parameters
        for encoding in parameters.encodings {
            encoding.maxBitrateBps = isLean ? NSNumber(value: leanAudioBitsPerSecond) : nil
        }
        sender.parameters = parameters
    }

    /// Sets each video section to send or only receive, as `plan` says. Takes effect with the next offer and answer.
    static func setDirections(_ sections: CallVideoSections, _ plan: CallSendPlan) {
        for (role, transceiver) in sections.transceivers {
            let direction: LKRTCRtpTransceiverDirection = plan.sends[role] ? .sendRecv : .recvOnly
            if transceiver.direction != direction {
                transceiver.setDirection(direction, error: nil)
            }
        }
    }

    /// Stops or lets each video section's sender send at once, as `plan` says. The direction waits for an offer,
    /// which takes seconds over a weak upload and never comes from a caller whose build doesn't know
    /// `CallSignal.Message.renegotiate`. Every other write to the parameters starts from what the sender has, so it
    /// keeps this.
    static func setVideoActive(_ sections: CallVideoSections, _ plan: CallSendPlan) {
        for (role, transceiver) in sections.transceivers {
            let parameters = transceiver.sender.parameters
            guard parameters.encodings.contains(where: { $0.isActive != plan.sends[role] }) else { continue }
            for encoding in parameters.encodings {
                encoding.isActive = plan.sends[role]
            }
            transceiver.sender.parameters = parameters
        }
    }

    /// Sets the video's largest bitrate, picture size and frame rate. WebRTC can change them
    /// during a call without a new offer, and still goes lower on its own for the network
    /// estimate or a busy encoder (`qualityLimitationReason`), so these are ceilings that never
    /// fight its adaptation.
    static func limitVideo(_ sender: LKRTCRtpSender, to limits: CallVideoLimits) {
        let parameters = sender.parameters
        for encoding in parameters.encodings {
            encoding.maxBitrateBps = NSNumber(value: limits.maxBitsPerSecond)
            encoding.scaleResolutionDownBy = NSNumber(value: limits.scaleDown)
            encoding.maxFramerate = NSNumber(value: limits.maxFramesPerSecond)
        }
        sender.parameters = parameters
    }

    /// The shared screen's video source. WebRTC's screen-sharing mode (`forScreenCast: true`)
    /// caps the H.265 and H.264 encoders' quantizer at 39 (`MaxAllowedFrameQP`), so VideoToolbox
    /// drops frames to stay under it, and turns off the quality scaler that lowers the picture
    /// size when the quantizer runs high. The share then plays like stop motion.
    static func screenSource(from factory: LKRTCPeerConnectionFactory) -> LKRTCVideoSource {
        factory.videoSource(forScreenCast: false)
    }

    /// The most `startVideoEstimate` lifts WebRTC's estimate to.
    static let videoStartBitsPerSecond = 2_500_000

    /// Lifts WebRTC's estimate of what this phone may send to `limits`, at most
    /// `videoStartBitsPerSecond`, just before a video starts sending. The estimate grows only with
    /// what the phone sends, so after voice alone it sits at WebRTC's 300 kbps start or lower. On
    /// 2026-11-17 an iPad's first shared frames backed up at that rate, WebRTC took the delay for a
    /// full network and cut the estimate to 125 kbps, and the screen went at 286x200 while the
    /// estimate climbed back for most of a minute. WebRTC also picks the picture's size from the
    /// estimate at the first frames and grows it a step every few seconds after, so the lift has
    /// to come first. With nothing sending, a lifted estimate falls back within about a second.
    /// WebRTC lowers it too when the network cannot carry it. `available` is the estimate now,
    /// which this never lowers.
    static func startVideoEstimate(_ connection: LKRTCPeerConnection, available: Double?, limits: CallVideoLimits) {
        let start = min(videoStartBitsPerSecond, limits.maxBitsPerSecond)
        guard (available ?? 0) < Double(start) else { return }
        connection.setBweMinBitrateBps(nil, currentBitrateBps: NSNumber(value: start), maxBitrateBps: nil)
    }

    /// The shared screen keeps its frame rate when bits or the encoder run short and sends a
    /// smaller picture instead, because softer text is easier to watch than a picture that jumps.
    /// It comes first in a share, so it gets sixteen times the camera's share of a network too
    /// slow for both, and the camera gives way.
    static func limitScreen(_ sender: LKRTCRtpSender, to limits: CallVideoLimits) {
        let parameters = sender.parameters
        parameters.degradationPreference = NSNumber(value: LKRTCDegradationPreference.maintainFramerate.rawValue)
        for encoding in parameters.encodings {
            encoding.bitratePriority = 16
        }
        sender.parameters = parameters
        limitVideo(sender, to: limits)
    }

    /// Asks the partner's phone to stop sending audio while this person is silent (Opus DTX).
    /// WebRTC has no setting for it, so it goes into the Opus line of the session description.
    static func withOpusDTX(_ description: LKRTCSessionDescription) -> LKRTCSessionDescription {
        LKRTCSessionDescription(type: description.type, sdp: addingOpusDTX(to: description.sdp))
    }

    /// Adds `usedtx=1` to each Opus `a=fmtp` line and leaves every other byte as it was.
    private static func addingOpusDTX(to sdp: String) -> String {
        let lines = sdp.components(separatedBy: "\r\n")
        let opusPayloadTypes = Set(lines.compactMap { line -> Substring? in
            guard let (payloadType, value) = attribute("a=rtpmap:", in: line),
                  value.lowercased().hasPrefix("opus/")
            else {
                return nil
            }
            return payloadType
        })
        return lines.map { line in
            guard let (payloadType, parameters) = attribute("a=fmtp:", in: line),
                  opusPayloadTypes.contains(payloadType),
                  !parameters.split(separator: ";").contains("usedtx=1")
            else {
                return line
            }
            return line + ";usedtx=1"
        }
        .joined(separator: "\r\n")
    }

    /// Splits `a=rtpmap:111 opus/48000/2` into `111` and `opus/48000/2`.
    private static func attribute(_ prefix: String, in line: String) -> (Substring, Substring)? {
        guard line.hasPrefix(prefix) else { return nil }
        let rest = line.dropFirst(prefix.count)
        guard let space = rest.firstIndex(of: " ") else { return nil }
        return (rest[..<space], rest[rest.index(after: space)...])
    }
}

/// How a call's media travels between the two phones.
nonisolated enum CallMediaPath: Equatable, Sendable {
    /// Straight between the phones, so only their own networks limit the video.
    case direct
    /// Through Cloudflare's TURN server, which Paeonia pays for by the gigabyte.
    case turn

    /// Either end of the connection in use on a TURN server sends everything through it.
    init(localCandidateType: String, remoteCandidateType: String?) {
        self = localCandidateType == "relay" || remoteCandidateType == "relay" ? .turn : .direct
    }
}

/// How hot the phone is, for the video it sends. At `fair` a lone camera steps down to 720p at 24 fps
/// and dual cameras step down progressively (front first, then back). At `serious` (`warm`) iOS lowers
/// FaceTime's frame rate and Paeonia asks the partner to send lighter video and recommends turning off
/// the front camera. At `critical` (`hot`) Apple asks apps to stop using the camera (WWDC19 session 422),
/// so Paeonia drops dual cameras and offers to turn the camera off.
nonisolated enum CallHeat: Int, Comparable, Equatable, Sendable {
    case normal = 0
    /// `ProcessInfo.ThermalState.fair`, without Low Power Mode.
    case fair = 1
    /// `serious`, or Low Power Mode, which asks apps to save energy.
    case warm = 2
    /// `critical`. The call screen also offers to turn the camera off.
    case hot = 3

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    init(_ thermalState: ProcessInfo.ThermalState, isLowPowerMode: Bool) {
        switch thermalState {
        case .critical: self = .hot
        case .serious: self = .warm
        case .fair: self = isLowPowerMode ? .warm : .fair
        default: self = isLowPowerMode ? .warm : .normal
        }
    }
}

/// How far dual cameras have stepped down while the phone stays at `CallHeat.fair`. First the front camera
/// drops to 480p at 24 fps; if the phone still hasn't cooled, the back camera drops to 720p at 24 fps too.
nonisolated enum CallFairStep: Equatable, Sendable {
    case first
    case second
}

/// The video limits for each camera lens, so dual cameras can run asymmetric quality (back 1080p@30,
/// front 720p@24) and step each lens down independently as the phone warms up.
nonisolated struct CallLensLimits: Equatable, Sendable {
    var front: CallVideoLimits
    var back: CallVideoLimits

    init(repeating limits: CallVideoLimits) {
        front = limits
        back = limits
    }

    init(front: CallVideoLimits, back: CallVideoLimits) {
        self.front = front
        self.back = back
    }

    subscript(_ lens: CallCameraLens) -> CallVideoLimits {
        get { lens == .front ? front : back }
        set {
            if lens == .front { front = newValue } else { back = newValue }
        }
    }

    func capped(by cap: CallVideoLimits) -> Self {
        Self(front: front.capped(by: cap), back: back.capped(by: cap))
    }
}

/// How big a phone shows a camera. The camera's phone captures and sends less for a small one.
nonisolated enum CallShownSize: String, Equatable, Sendable {
    case large
    case small
}

/// How big this phone shows each camera (`CallOverlayModel.camerasShown`).
nonisolated struct CallCamerasShown: Equatable, Sendable {
    /// The partner's camera, which their phone captures for.
    var partner: CallShownSize
    /// This phone's own camera. While it is large the camera captures full size, so the person's own
    /// big picture stays sharp however the partner shows it.
    var own: CallShownSize

    /// Nothing shows either camera before the call's overlay does.
    static let small = Self(partner: .small, own: .small)
}

/// The most one video sender may send. The camera has a table for the phone's heat at each size the
/// partner shows it, and the shared screen has one, the same on every path: TURN costs more than a
/// direct path, and the call spends it for the picture (2026-11-17). Sleep mode has one limit for
/// the camera. These are the only place the limits live.
nonisolated struct CallVideoLimits: Equatable, Sendable {
    var maxBitsPerSecond: Int
    /// How much WebRTC shrinks the picture before it encodes it. The camera captures 1080p, or
    /// about 640x480 for a lone camera shown small and in sleep mode (`CallCameras`), and the
    /// screen about 1280x720's pixel count (`CallScreenCapture`).
    var scaleDown: Double
    /// Also the camera's capture rate, because capturing costs heat too, and the most frames a
    /// second the shared screen hands WebRTC.
    var maxFramesPerSecond: Int

    init(heat: CallHeat = .normal, shown: CallShownSize = .large) {
        self = switch shown {
        case .large: Self.large(for: heat)
        case .small: Self.small(for: heat)
        }
    }

    private init(_ maxBitsPerSecond: Int, _ scaleDown: Double, _ maxFramesPerSecond: Int) {
        self.maxBitsPerSecond = maxBitsPerSecond
        self.scaleDown = scaleDown
        self.maxFramesPerSecond = maxFramesPerSecond
    }

    /// The camera the partner shows large sends 1080p at up to 4 Mbps, which looks sharp full
    /// screen on an iPad, and replaces WebRTC's own limit, which would hold 1080p at 2.5 Mbps and
    /// 320x180 at 600 kbps. Already at `fair`, and at `warm` (`serious` / Low Power Mode), it steps down
    /// to 720p at 24 frames a second, a third of the pixels each second that 1080p at 30 takes, and a hot
    /// phone sends 540p at 15, an eighth. Both still show a face well on a phone.
    private static func large(for heat: CallHeat) -> CallVideoLimits {
        switch heat {
        case .normal: CallVideoLimits(4_000_000, 1, 30)
        case .fair, .warm: CallVideoLimits(1_500_000, 1.5, 24)
        case .hot: CallVideoLimits(600_000, 2, 15)
        }
    }

    /// The camera the partner shows small, which captures about 640x480 (`CallCameras`), more than a
    /// 104 by 152 point preview shows even on an iPhone's 3x screen. It sends 15 frames a second,
    /// and a warm or hot phone lowers it before a shared screen beside it: 10 frames a second and
    /// 400 kbps when warm, and half its size at 150 kbps when hot.
    private static func small(for heat: CallHeat) -> CallVideoLimits {
        switch heat {
        case .normal: CallVideoLimits(1_500_000, 1, 15)
        case .fair: CallVideoLimits(800_000, 1, 15)
        case .warm: CallVideoLimits(400_000, 1, 10)
        case .hot: CallVideoLimits(150_000, 2, 10)
        }
    }

    /// The camera in sleep mode, which captures small as it does when the partner shows it small
    /// (`CallCameras`), about 640x360, and sends half of that, about 320x180, at 20 frames a second
    /// and up to 150 kbps. The partner sees it dimmed under black, where a soft picture that moves
    /// smoothly looks better than a sharp one that jumps. That is the same pixels each second as
    /// 640x360 at 5, a fifty-fourth of 1080p at 30's and a seventh of a hot phone's 540p at 15, so a
    /// night with the camera on stays under every limit heat sets, and heat changes nothing in it.
    /// 150 kbps is what a camera shown small gets on a hot phone, and the least the call
    /// counts as a working video (`CallConnectionHealth`). Eight hours of it are about half a
    /// gigabyte.
    static let sleep = CallVideoLimits(150_000, 2, 20)

    /// What a trial of a weak upload sends (`CallUplink`). On the probe after the hold had lifted, an uncapped trial's
    /// main video sent 93 to 177 kbps in its first three samples while WebRTC left its estimate out, and one capped
    /// here 281 to 736 kbps.
    static let uplinkTrial = CallVideoLimits(300_000, 1, 60)

    /// What each video sends while the partner's upload is weak (`CallSignal.Message.upload`), because the partner's
    /// feedback on it shares that upload with their voice. At 600 kbps the probe's free phone still made up 15% of the
    /// weak phone's voice in one 2 s late in one of three 120 s holds.
    static let partnerWeakUpload = CallVideoLimits(300_000, 1, 60)

    /// The most every video sends for a weak upload, this phone's in a trial (`CallSendPlan.videoLimit`) or the
    /// partner's, or nil while neither is weak.
    static func forUploads(trial: CallVideoLimits?, partnerUploadIsWeak: Bool) -> CallVideoLimits? {
        guard partnerUploadIsWeak else { return trial }
        return trial?.capped(by: .partnerWeakUpload) ?? .partnerWeakUpload
    }

    /// What the partner asks this phone to stay under while their phone is warm or hot, cutting their
    /// decode and radio load without restarting cameras.
    static let partnerThermalCap = CallVideoLimits(1_500_000, 1.5, 24)

    /// Returns the stricter ceiling of `self` and `other` on bitrate, resolution scale and frame rate.
    func capped(by other: CallVideoLimits) -> CallVideoLimits {
        CallVideoLimits(
            min(maxBitsPerSecond, other.maxBitsPerSecond),
            max(scaleDown, other.scaleDown),
            min(maxFramesPerSecond, other.maxFramesPerSecond)
        )
    }

    /// Per-lens limits while both cameras send: the back camera captures 1080p and starts at 1080p@30,
    /// while the front camera captures 720p and starts at 720p@24. At `fair`, the front camera drops to
    /// 480p@24 first (`CallFairStep.first`), and if the phone stays `fair`, the back camera drops to
    /// 720p@24 (`CallFairStep.second`). At `warm` (`serious`), both step lower while the call offers to
    /// turn off the front camera. A pair the partner shows small uses `small(for:)`.
    static func ofBothCameras(
        heat: CallHeat, fairStep: CallFairStep, shown: CallShownSize
    ) -> CallLensLimits {
        if shown == .small {
            return CallLensLimits(repeating: CallVideoLimits(heat: heat, shown: .small))
        }
        let back: CallVideoLimits = switch heat {
        case .normal: CallVideoLimits(2_500_000, 1, 30)
        case .fair where fairStep == .first: CallVideoLimits(2_500_000, 1, 30)
        case .fair: CallVideoLimits(1_500_000, 1.5, 24)
        case .warm: CallVideoLimits(1_000_000, 1.5, 20)
        case .hot: CallVideoLimits(600_000, 2, 15)
        }
        let front: CallVideoLimits = switch heat {
        case .normal: CallVideoLimits(1_200_000, 1, 24)
        case .fair: CallVideoLimits(600_000, 1.5, 24)
        case .warm, .hot: CallVideoLimits(400_000, 1.5, 15)
        }
        return CallLensLimits(front: front, back: back)
    }

    /// The shared screen comes first in a share. It sends up to 30 frames a second, so scrolling
    /// and moving between apps look smooth, at up to 4 Mbps, because at 2.5 Mbps an iPhone's busy
    /// screen dropped a third of its frames while 8.9 Mbps went unused. ScreenCaptureKit sends up
    /// to 60 a second on iOS, where its frame interval cannot be set. A warm phone keeps the
    /// screen whole at 30 frames a second and 2.5 Mbps, and a hot one sends two thirds of its
    /// size at 24, while the camera beside it gives way first.
    static func screen(heat: CallHeat = .normal) -> CallVideoLimits {
        switch heat {
        case .normal: CallVideoLimits(4_000_000, 1, 30)
        case .fair: CallVideoLimits(3_000_000, 1, 30)
        case .warm: CallVideoLimits(2_500_000, 1, 30)
        case .hot: CallVideoLimits(1_000_000, 1.5, 24)
        }
    }
}

/// Offers H.265 first. Every iPhone that runs iOS 27 encodes it in hardware, and it needs fewer
/// bits than H.264 for the same picture. LiveKit's default factory leaves it out although the
/// build has the encoder. Its encoder is `CallH265Encoder`, which caps a frame's size.
nonisolated final class CallVideoEncoderFactory: NSObject, LKRTCVideoEncoderFactory {
    private let defaults = LKRTCDefaultVideoEncoderFactory()
    /// The H.265 encoders this factory made, for `scripts/call-media-probe`.
    let h265Encoders = NSHashTable<CallH265Encoder>.weakObjects()

    func createEncoder(_ info: LKRTCVideoCodecInfo) -> (any LKRTCVideoEncoder)? {
        guard info.name == kLKRTCVideoCodecH265Name else { return defaults.createEncoder(info) }
        let encoder = CallH265Encoder(codecInfo: info)
        h265Encoders.add(encoder)
        return encoder
    }

    func supportedCodecs() -> [LKRTCVideoCodecInfo] {
        [LKRTCVideoCodecInfo(name: kLKRTCVideoCodecH265Name)] + defaults.supportedCodecs()
    }
}
