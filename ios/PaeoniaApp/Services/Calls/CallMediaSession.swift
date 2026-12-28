import Foundation
import Network
@preconcurrency import LiveKitWebRTC

/// The audio and video connection between the two phones for one call, set up over the relay.
///
/// Audio, the camera and the shared screen are all in the first offer, so turning a camera or a
/// screen share on or off swaps a video sender's track and never needs a new offer. The caller
/// offers whenever the partner's phone is in the relay room and the phones are not connected. Such
/// a later offer restarts the network path (an ICE restart), which is how the call recovers after a
/// drop or a network change. A weak upload changes what a phone sends (`CallSendPlan`) with an offer
/// that keeps the path, which the answering phone asks the caller for.
///
/// Both phones start the session while the call rings. A ringing phone takes the caller's
/// newest offer but holds its answer, and sends nothing at all, until its person answers on it
/// (`answer()`). So no sound or picture leaves it before then, and only the device that answered
/// ever answers the offer when the partner has several.
///
/// The app on the partner's phone can come back during the call with a new connection, after iOS
/// closed it or when the partner moved the call to another of their devices. Its offer or answer
/// then carries new encryption keys, which WebRTC cannot move an open connection to, so this
/// phone starts a new connection of its own (`replaceConnection`).
final class CallMediaSession {
    nonisolated enum Role: Sendable {
        /// Sends the offers. The phone that started the call.
        case offerer
        case answerer
    }

    /// True when the phones reached each other, false when the connection dropped.
    var onConnectionChange: ((Bool) -> Void)?
    /// The partner's app came back with a new connection, and this phone started one too.
    var onPartnerReturned: (() -> Void)?
    /// What this phone's cameras do and send, each time either changes.
    var onLocalCameras: ((CallLocalCameras) -> Void)?
    /// What the partner's cameras send, as their phone says.
    var onPartnerCameras: ((CallCameraSending) -> Void)?
    /// Whether this phone and the partner's are held on their sides, each time either changes, because a
    /// phone shows its main camera wide then (`CallCameraCrop`).
    var onHolds: ((_ isTurned: Bool, _ partnerIsTurned: Bool) -> Void)?
    var onFraming: ((CallCameraFraming?) -> Void)?
    /// The partner started or stopped sharing their screen, and how their phone lies from it, which is none
    /// while no share runs (`CallSignal.Message.screen`).
    var onPartnerScreen: ((_ isOn: Bool, _ sideways: CallShareSideways) -> Void)?
    /// The partner started sending both cameras after this phone did, so this phone's person keeps the camera
    /// that runs (`CallTurns`).
    var onBothCamerasTaken: (() -> Void)?
    /// Heat or Low Power Mode, or a phone found unable, stops both cameras for a while, so the person's choice of
    /// both should narrow to the camera that runs (`CallCameraChoice.narrow`).
    var onBothCamerasBlocked: ((CallBothCamerasBlock) -> Void)?
    /// The camera that ran alone failed to start or sent no first frame in time, so this phone's person's
    /// camera turns off, and the partner's phone stops waiting for it. A tap tries it again.
    var onCameraFailed: (() -> Void)? {
        get { cameras.onAloneFailed }
        set { cameras.onAloneFailed = newValue }
    }
    /// The partner took a photo of this person's video, or a screenshot of their shared screen.
    var onPartnerCapture: ((CallCapture) -> Void)?
    /// The partner sent a heart.
    var onPartnerHeart: (() -> Void)?
    /// The partner opened something to do together, with the round's turn (`CallSignal.Message.together`).
    var onPartnerTogether: ((CallTogether, Int?) -> Void)?
    /// The partner's phone said how it has sleep mode (`CallSleep.receive`).
    var onPartnerSleep: ((CallSleepMode) -> Void)?
    /// The partner's phone said whether its person seems to sleep, with its own counter.
    var onPartnerRest: ((CallRest, _ counter: Int) -> Void)?
    /// The partner's phone left the relay, came back with a new connection, or their call moved to
    /// another device, so what it said about its rest no longer counts.
    var onPartnerAway: (() -> Void)?
    /// The partner muted or unmuted their microphone.
    var onPartnerMuted: ((Bool) -> Void)?
    /// Each change to this phone's screen share, with what the call says about it.
    var onScreenShare: ((CallScreenShare, CallShareNotice?) -> Void)?
    /// Whose end of the call is weak, or nil while both are fine (`CallConnectionHealth`).
    var onWeakConnection: ((CallWeakSide?) -> Void)?
    /// Whose connection paused this phone's video, or nil while it sends (`CallUplink`).
    var onVideoPaused: ((CallWeakSide?) -> Void)?
    /// Each `CallStatsLog` sample while the phones are connected.
    var onStatsSample: ((CallStatsSample) -> Void)?
    /// Each moment of the call's first sound, once, with when the stats showed it.
    var onFirstSound: ((CallSoundMoment, ContinuousClock.Instant) -> Void)?
    /// The phone moved to another network, so this phone starts a new connection.
    var onNetworkChange: (() -> Void)?

    let role: Role
    private let relay: CallRelay
    var relayRoundTrip: Double? { relay.roundTripSeconds }
    /// Relay only for someone who paused their location, from the call's start or from the moment they pause
    /// (`hideAddress`), and then for the rest of the call. No message names another address of this phone then.
    private(set) var servers: CallIceServers
    private(set) var peerConnection: LKRTCPeerConnection
    /// The servers `peerConnection` was made with. One made before the pause can keep a direct path.
    private var connectionServers: CallIceServers
    /// No relay answered when this phone last had to hide its address. `CallEngine` takes it back once the relay
    /// carries the call or the pause is over.
    var isRelaySilent = false
    private let observer: PeerConnectionObserver
    private let audioTrack: LKRTCAudioTrack
    let cameras: CallCameraMedia
    let screen: CallScreenMedia
    private let statsLog = CallStatsLog()
    /// The connection's tracks are on its transceivers.
    private var isAttached = false
    /// Its sound goes into `CallSoundHistory`, for photos of the call.
    private var remoteAudioTrack: LKRTCAudioTrack? {
        didSet {
            guard oldValue !== remoteAudioTrack else { return }
            oldValue?.remove(CallSoundHistory.shared)
            remoteAudioTrack?.add(CallSoundHistory.shared)
        }
    }
    private var choice: CallCameraChoice
    /// What the cameras do under the conditions (`applyVideo`).
    private(set) var cameraPlan = CallCameraPlan.off
    private var isMuted: Bool
    private(set) var isConnected = false
    /// The phones reached each other at least once in this call.
    private var hasConnected = false
    private var heat: CallHeat
    private var isLowPowerMode: Bool
    /// How far dual cameras have stepped down while this phone stays in `CallHeat.fair`.
    private var fairStep = CallFairStep.first
    /// Escalates `fairStep` from `.first` to `.second` if dual cameras remain at `.fair`.
    private var fairEscalation: Task<Void, Never>?
    /// The partner's phone is warm or hot and asked this phone to cap its outbound video.
    private var partnerThermalCap = false
    /// Whether this phone has asked the partner to cap their video (`heat >= .warm`).
    private var sendsThermalCap: Bool
    /// The partner's phone sends both cameras, by its newest `camera` message.
    private var partnerSendsBoth = false
    /// This phone and the partner's are held on their sides, by `CallHoldSensor` and the partner's
    /// newest `hold` message.
    private var isTurned = CallHoldSensor.shared.heldSideways.of(.front), partnerIsTurned = false
    /// How this phone is held on its side as the person looks at it and as gravity hangs it. `isTurned` is the
    /// main camera's: the person's for the front camera and gravity's for the back one, which films the world.
    private var held = CallHoldSensor.shared.heldSideways
    /// This phone's screen and the strip it shows the partner's second picture in, and the partner's
    /// (`CallScreenShapes`).
    private var shapes = CallScreenShapes.fallback
    private var partnerShapes = CallScreenShapes.fallback
    private var framingForPartner: CallCameraFraming?
    /// WebRTC's newest estimate of what this phone may send, from the stats.
    private var availableBitsPerSecond: Double?
    private var health = CallConnectionHealth()
    /// Each change of whether it is weak goes to the partner's phone.
    var uplink = CallUplink() {
        didSet {
            if uplink.isUploadWeak != oldValue.isUploadWeak {
                send(.upload(isWeak: uplink.isUploadWeak))
            }
        }
    }
    /// The partner's phone says its upload is weak (`CallSignal.Message.upload`).
    var partnerUploadIsWeak = false
    /// What this phone sends, from `uplink`.
    var sendPlan = CallSendPlan.full
    /// The caller keeps whether the partner's phone asked for lean audio (`CallSignal.Message.renegotiate`).
    var partnerWantsLeanAudio = false
    /// The caller's newest offer listed RED, nil before its first.
    var offeredRED: Bool?
    /// The answering phone's newest lean audio wish it sent the caller.
    var askedLeanAudio = false
    /// The answering phone asked the caller for an offer and has not had one since.
    var isAskPending = false
    /// The partner's build says what its upload is (`CallSignal.Message.upload`), so it also offers when asked
    /// (`CallSignal.Message.renegotiate`). 1.0 does neither.
    var partnerKnowsRenegotiate = false
    /// Which phone's screen share runs when both start one, and which phone's both cameras.
    private var shareTurns = CallTurns()
    /// How this phone lies from the screen it shares (`CallScreenCapture.onSideways`), none while it shares none.
    private var shareSideways = CallShareSideways()
    private var bothTurns = CallTurns()
    /// Sleep mode and this phone's rest as the engine last set them, to say again when the partner
    /// appears. Sleep mode also sets the cameras' plan.
    private var sleep = CallSleep()
    /// How big this phone shows each camera. The partner's is said again when the partner appears,
    /// and this phone's own keeps its cameras full size while it is large.
    private var camerasShown: CallCamerasShown
    /// How big the partner's phone shows this phone's cameras, as the cameras' plan follows it.
    /// Large until their phone says otherwise, so a call starts sharp.
    private var camerasShownByPartner = CallShownSize.large
    /// Waits before the cameras follow the partner's phone to small (`shrinkDelay`).
    private var camerasShrink: Task<Void, Never>?
    /// How big this phone shows its own cameras, as the cameras' plan follows it.
    private var shownHere: CallShownHere
    /// Waits before the cameras follow this phone's screen to small (`CallShownHere.shrinkDelay`).
    private var ownShrink: Task<Void, Never>?
    /// The number of the newest offer: the one this phone sent, whose answer alone applies, or on
    /// the answering phone the one it took.
    private var offerNumber = Int.random(in: 1...1_000_000_000)
    /// A ringing phone whose person has not answered on it. It sends nothing to the relay.
    private var isHeld: Bool
    /// The offer that waits in `work`, so another reason to offer needs no second one.
    private var queuedOffer: OfferKind?
    /// An offer for a new plan came while the newest offer waited for its answer, which sends it.
    private var isUpdateWaiting = false
    /// When this phone sent its newest offer, and its kind.
    private var offerSent: (at: ContinuousClock.Instant, kind: OfferKind)?
    /// The newest `CallSignal.devicesVersion` the partner's messages carried. A message with an
    /// older one comes from the device the partner's call moved away from, which can still offer
    /// or answer before it hears of the move, and is dropped.
    private var partnerDevicesVersion = 0
    /// Candidates that arrived before a session description they belong to.
    private var pendingCandidates: [LKRTCIceCandidate] = []
    /// Every relay message and every reason to offer, handled one at a time in order, so a
    /// candidate never overtakes the description it belongs to.
    private let work: AsyncStream<Work>.Continuation
    private var workTask: Task<Void, Never>?
    private let pathMonitor = NWPathMonitor()
    private var lastInterface: NWInterface.InterfaceType?
    private var pathMonitorHasReported = false
    /// Set while `replaceConnection` reports the old connection's end, which needs no new relay socket.
    private var isReplacingConnection = false
    /// This phone moved the call to the relay, and the partner's phone starts afresh too, so this one says its
    /// state again once they are connected.
    private var saysStateOnceConnected = false
    /// The caller's newest offer and its candidates while this phone rings, for the new connection if the call
    /// moves to the relay then. The caller ignores an ask for another offer that comes soon after this one.
    private var heldOffer: (sdp: String, number: Int)?
    private var heldCandidates: [LKRTCIceCandidate] = []

    /// A restart offer also carries the plan, so it covers an update.
    enum OfferKind: Comparable {
        /// Applies a new `CallSendPlan` on the same network path.
        case update
        case restart
    }

    private enum Work {
        case signal(CallSignal.Message, devicesVersion: Int)
        case partnerPresent
        case partnerAbsent
        case offer
        case answer
        case moveToRelay
    }

    init(
        callID: UUID,
        devicesVersion: Int,
        role: Role,
        servers: CallIceServers,
        backend: CallBackend,
        initialTicket: WidgetLiveTicket? = nil,
        partnerCameraFeeds: CallByLane<CallVideoFeed>,
        localCameraFeeds: CallByLane<CallVideoFeed>,
        partnerScreenFeed: CallVideoFeed,
        isMuted: Bool,
        camera: CallCameraChoice,
        heat: CallHeat,
        isLowPowerMode: Bool = false,
        camerasShown: CallCamerasShown,
        encryption: PaeoniaEncryption = .shared
    ) throws {
        let factory = CallMediaFactory.shared
        let observer = PeerConnectionObserver()
        self.role = role
        self.servers = servers
        connectionServers = servers
        peerConnection = try Self.makePeerConnection(servers: servers, observer: observer)
        self.observer = observer
        choice = camera
        isHeld = role == .answerer
        self.heat = heat
        self.isLowPowerMode = isLowPowerMode
        sendsThermalCap = heat >= .warm
        self.camerasShown = camerasShown
        shownHere = CallShownHere(isCameraOn: camera.isOn, shown: camerasShown.own)
        relay = CallRelay(
            callID: callID,
            devicesVersion: devicesVersion,
            role: role == .offerer ? .offerer : .answerer,
            ticketProvider: { callID in try await backend.liveTicket(callID: callID) },
            initialTicket: initialTicket,
            encryption: encryption
        )
        audioTrack = factory.audioTrack(
            with: factory.audioSource(with: LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)),
            trackId: "audio"
        )
        self.isMuted = isMuted
        cameras = CallCameraMedia(factory: factory, localFeeds: localCameraFeeds, partnerFeeds: partnerCameraFeeds)
        screen = CallScreenMedia(factory: factory, partnerFeed: partnerScreenFeed)
        let (stream, continuation) = AsyncStream.makeStream(of: Work.self)
        work = continuation

        if role == .offerer {
            addTransceivers()
        }
        observer.session = self
        cameras.onStaged = { [weak self] staged in self?.send(.camera(staged)) }
        cameras.onChange = { [weak self] in self?.reportCameras() }
        cameras.onPairTriesChange = { [weak self] in self?.applyVideo() }
        CallHoldSensor.shared.follow { [weak self] in self?.heldChanged($0) }
        CallHoldSensor.shared.onScreenHoldChange = { [weak self] in self?.screen.holdChanged() }
        watchScreen()
        applyVideo()
        relay.onSignal = { continuation.yield(.signal($0, devicesVersion: $1)) }
        relay.onPartnerPresent = { continuation.yield(.partnerPresent) }
        relay.onPartnerAbsent = { continuation.yield(.partnerAbsent) }
        workTask = Task { [weak self] in
            for await item in stream {
                await self?.handle(item)
            }
        }
    }

    static func peerConfiguration(servers: CallIceServers) -> LKRTCConfiguration {
        let configuration = LKRTCConfiguration()
        configuration.iceServers = servers.iceServers.map {
            LKRTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential)
        }
        configuration.iceTransportPolicy = servers.relayOnly ? .relay : .all
        configuration.sdpSemantics = .unifiedPlan
        configuration.bundlePolicy = .maxBundle
        configuration.rtcpMuxPolicy = .require
        configuration.continualGatheringPolicy = .gatherContinually
        // A ringing phone gathers its candidates before it answers, and they go out at the answer.
        configuration.iceCandidatePoolSize = 1
        // Without it a connection that is told to use the relay only goes on using every address of a network the
        // phone joins later, until the next ICE restart (`hideAddress`).
        configuration.shouldSurfaceIceCandidatesOnIceTransportTypeChanged = true
        return configuration
    }

    private static func makePeerConnection(
        servers: CallIceServers,
        observer: PeerConnectionObserver
    ) throws -> LKRTCPeerConnection {
        let configuration = peerConfiguration(servers: servers)
        guard let peerConnection = CallMediaFactory.shared.peerConnection(
            with: configuration,
            constraints: LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil),
            delegate: observer
        ) else {
            throw CallMediaError.couldNotCreateConnection
        }
        return peerConnection
    }

    /// Reads the partner's voice level on a background queue so `connection.transceivers` and
    /// `receiver.sources` never stall `@MainActor` waiting on WebRTC's signaling/worker threads.
    /// It takes the current connection each time, because a reconnect swaps it.
    func readPartnerVoice() async -> CallVoiceSample? {
        let connection = peerConnection
        return await withCheckedContinuation { continuation in
            Self.voiceReadQueue.async {
                continuation.resume(returning: CallVoiceSample.read(connection))
            }
        }
    }

    nonisolated private static let voiceReadQueue = DispatchQueue(
        label: "no.paeonia.app.call-voice-meter", qos: .userInitiated)

    /// Also reports the cameras' first plan, which `init` made before the engine could hear it.
    func start() {
        reportCameras()
        // The first plan came before the engine could hear a block.
        narrowIfBlocked()
        applyMute()
        relay.start()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated { self?.networkChanged(path) }
        }
        pathMonitor.start(queue: .main)
    }

    func close() {
        // Off before the share ends, so the share's end does not start the cameras again.
        choice.isOn = false
        CallHoldSensor.shared.stopFollowing()
        cameras.close()
        camerasShrink?.cancel()
        ownShrink?.cancel()
        fairEscalation?.cancel()
        screen.close()
        statsLog.stop()
        pathMonitor.cancel()
        work.finish()
        workTask?.cancel()
        relay.stop()
        remoteAudioTrack = nil
        observer.session = nil
        peerConnection.close()
    }

    /// The person answered on this phone. It answers the caller's newest offer, now or when one
    /// arrives, and from here on sends like any phone in the call.
    func answer() {
        work.yield(.answer)
    }

    /// This phone's `CallSignal.devicesVersion`, which goes on each message it sends.
    var devicesVersion: Int {
        get { relay.devicesVersion }
        set { relay.devicesVersion = newValue }
    }

    /// Reconnects the relay now. When the partner is back in the room, the caller offers again.
    func restart() {
        guard !isReplacingConnection else { return }
        relay.reconnectNow()
    }

    // MARK: Signaling

    // swiftlint:disable:next cyclomatic_complexity
    private func handle(_ item: Work) async {
        // Until the call connects there is no conversation to keep, so nothing more happens on the old connection.
        if !hasConnected { await moveToRelay() }
        switch item {
        case .partnerPresent:
            guard !isHeld else { return }
            // The partner may have missed the last state and connection messages while their phone
            // reconnected.
            sendState()
            send(.connection(isWeak: health.isMineWeak))
            guard !isConnected else {
                resendNegotiation()
                return
            }
            switch role {
            case .offerer:
                queueOffer(.restart)
            case .answerer:
                // The caller's phone may still be connected to this person's other device, or to
                // this app before iOS closed it, and then would not offer by itself.
                send(.restart)
            }
        case .partnerAbsent:
            onFraming?(nil)
            onPartnerAway?()
        case let .signal(message, devicesVersion):
            guard devicesVersion >= partnerDevicesVersion else { return }
            if devicesVersion > partnerDevicesVersion {
                // The partner's call is on another of their devices now.
                onFraming?(nil)
                onPartnerAway?()
            }
            partnerDevicesVersion = devicesVersion
            await receive(message)
        case .offer:
            let kind = queuedOffer ?? .restart
            queuedOffer = nil
            await sendOffer(kind)
        case .answer:
            guard isHeld else { return }
            isHeld = false
            (heldOffer, heldCandidates) = (nil, [])
            await sendAnswer()
            sendState()
        case .moveToRelay:
            await moveToRelay()
        }
    }

    private func sendState() {
        send(.camera(cameras.staged))
        sendHold()
        send(.framing(framingForPartner))
        sendScreen()
        send(.bothCameras(turn: bothTurns.own))
        sendSleepState()
        send(.shown(camerasShown.partner))
        send(.thermalCap(sendsThermalCap))
        send(.muted(isMuted))
        send(.upload(isWeak: uplink.isUploadWeak))
    }

    /// Every message to the partner's phone goes through here, so a ringing phone sends nothing and one that
    /// hides its address never sends it.
    func send(_ message: CallSignal.Message) {
        guard !isHeld, let message = servers.relayOnly ? message.hidingAddress : message else { return }
        relay.send(message)
    }

    /// Offers once for every reason to offer that arrives before the offer goes out.
    func queueOffer(_ kind: OfferKind) {
        if let queued = queuedOffer {
            queuedOffer = max(queued, kind)
            return
        }
        queuedOffer = kind
        work.yield(.offer)
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func receive(_ message: CallSignal.Message) async {
        switch message {
        case let .offer(sdp, number) where role == .answerer:
            await acceptOffer(sdp, number: number)
        case let .answer(sdp, number) where role == .offerer:
            await acceptAnswer(sdp, number: number)
        case let .candidate(candidate):
            await receive(candidate)
        case let .camera(sending):
            guard !isHeld else { return }
            partnerCamerasHeard(sending)
        case let .hold(isTurned, shapes) where !isHeld:
            partnerHoldHeard(isTurned, shapes: shapes)
        case let .framing(framing) where !isHeld:
            onFraming?(framing)
        case let .screen(turn, sideways):
            guard !isHeld else { return }
            shareTurns.partnerChanged(to: turn)
            onPartnerScreen?(turn != nil, turn == nil ? CallShareSideways() : sideways)
            if shareTurns.ownGivesWay(isCaller: role == .offerer) {
                screen.stop(notice: .partnerSharing)
            }
        case let .bothCameras(turn) where !isHeld:
            if bothTurns.partnerTakesOver(
                turn, isCaller: role == .offerer, canRun: cameraPlan.bothBlock != .unsupported) {
                onBothCamerasTaken?()
            }
        case let .connection(isWeak):
            guard !isHeld else { return }
            if health.isPartnersWeak != isWeak {
                CallStatsLog.note("the partner's phone says its sending reaches this one \(isWeak ? "badly" : "well")")
            }
            health.isPartnersWeak = isWeak
            onWeakConnection?(health.weakSide)
        case let .capture(capture) where !isHeld:
            onPartnerCapture?(capture)
        case .heart where !isHeld:
            onPartnerHeart?()
        case let .together(together, turn) where !isHeld:
            onPartnerTogether?(together, turn)
        case let .sleep(wire) where !isHeld:
            onPartnerSleep?(wire.mode(receivedAt: .now))
        case let .rest(rest, counter) where !isHeld:
            onPartnerRest?(rest, counter)
        case let .shown(size) where !isHeld:
            followShownByPartner(size)
        case let .thermalCap(isCapped) where !isHeld:
            guard partnerThermalCap != isCapped else { return }
            partnerThermalCap = isCapped
            applyVideo()
        case let .upload(isWeak) where !isHeld:
            if !isWeak {
                // Only a weak upload leans the voice. The ask for the full voice that comes next offers.
                partnerWantsLeanAudio = false
            }
            if partnerUploadIsWeak != isWeak {
                CallStatsLog.note("the partner's phone says its upload is \(isWeak ? "weak" : "fine")")
                partnerUploadIsWeak = isWeak
                applyVideo()
            }
            // After the upload is known, so the first ask goes by it.
            if !partnerKnowsRenegotiate {
                partnerKnowsRenegotiate = true
                setSendPlan()
                negotiatePlan()
            }
        case let .muted(isMuted) where !isHeld:
            onPartnerMuted?(isMuted)
        case .restart where role == .offerer:
            // An answering phone asks as it joins the room, just as this phone offers on seeing it
            // join. A second offer would take back the first after the partner answered it.
            if peerConnection.signalingState == .haveLocalOffer, let offerSent, offerSent.kind == .restart,
               ContinuousClock.now - offerSent.at < Self.offerAnswerWindow {
                return
            }
            queueOffer(.restart)
        case let .renegotiate(leanAudio) where role == .offerer:
            CallStatsLog.note("the partner's phone asks for an offer, \(leanAudio ? "with" : "without") lean audio")
            partnerWantsLeanAudio = leanAudio
            queueOffer(.update)
        case .offer, .answer, .restart, .hold, .framing, .bothCameras, .capture, .heart, .together,
             .sleep, .rest, .shown, .thermalCap, .muted, .renegotiate, .upload:
            break
        }
    }

    private func acceptAnswer(_ sdp: String, number: Int) async {
        guard number == offerNumber else { return }
        if isFromNewConnection(sdp) {
            // The partner's app came back, or the partner's other device answered after the
            // one the call is moving from. The answer belongs to the old connection's offer,
            // so a new connection offers again.
            partnerReturned()
            queueOffer(.restart)
            return
        }
        guard peerConnection.signalingState == .haveLocalOffer else { return }
        try? await peerConnection.setRemoteDescription(LKRTCSessionDescription(type: .answer, sdp: sdp))
        await addPendingCandidates()
        if offerSent?.kind == .update {
            CallStatsLog.note("the partner's phone took offer \(number), which kept the network path")
        } else {
            // The answering phone ignored the state messages it heard while it rang. An update's answer comes from
            // a phone that heard them, and on a weak upload each message costs the voice.
            sendState()
        }
        if isUpdateWaiting {
            queueOffer(.update)
        } else {
            offerIfPlanChanged()
        }
    }

    private func sendOffer(_ kind: OfferKind) async {
        do {
            if peerConnection.signalingState == .haveLocalOffer {
                guard kind == .restart else {
                    isUpdateWaiting = true
                    return
                }
                // The partner's phone rejoined before it answered, so the last offer is lost.
                try await peerConnection.setLocalDescription(LKRTCSessionDescription(type: .rollback, sdp: ""))
            }
            // The first offer carries the plan.
            guard kind == .restart || peerConnection.remoteDescription != nil else { return }
            if kind == .restart, peerConnection.localDescription != nil {
                peerConnection.restartIce()
            }
            let withRED = prepareOffer()
            let offer = try await CallCodecs.withOpusDTX(peerConnection.offer(
                for: LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            ))
            try await peerConnection.setLocalDescription(offer)
            offerNumber += 1
            (offeredRED, isUpdateWaiting) = (withRED, false)
            send(.offer(sdp: offer.sdp, number: offerNumber))
            offerSent = (.now, kind)
            if kind == .update {
                let codecs = withRED ? "" : ", no RED"
                CallStatsLog.note("offer \(offerNumber) keeps the network path for \(sendPlan.line)\(codecs)")
            }
        } catch {
            // The next time the partner joins, or the call's connect timer, tries again.
        }
    }

    /// Adds the waiting candidates that belong to the remote description just set. The others
    /// wait for theirs, up to `maxWaitingCandidates`.
    private func addPendingCandidates() async {
        let ufrag = peerConnection.remoteDescription.flatMap { CallSDP.ufrag(in: $0.sdp) }
        var waiting: [LKRTCIceCandidate] = []
        for candidate in pendingCandidates {
            if let candidateUfrag = CallSDP.candidateUfrag(candidate.sdp), candidateUfrag != ufrag {
                waiting.append(candidate)
            } else {
                try? await peerConnection.add(candidate)
            }
        }
        pendingCandidates = Array(waiting.suffix(Self.maxWaitingCandidates))
    }

    /// Sends again what either phone may have lost while its socket to the relay was away, which is when the relay
    /// drops messages: the caller's offer that waits for its answer, under the same number so a late answer still
    /// applies, and the answering phone's ask. Without it the caller waits for the answer for the rest of the call.
    private func resendNegotiation() {
        switch role {
        case .offerer:
            guard peerConnection.signalingState == .haveLocalOffer, let offer = peerConnection.localDescription else {
                return
            }
            CallStatsLog.note("sends offer \(offerNumber) again")
            send(.offer(sdp: offer.sdp, number: offerNumber))
        case .answerer:
            if isAskPending || needsOffer {
                negotiatePlan()
            }
        }
    }

    private static let streamID = "paeonia"
    /// Candidates of a description that never comes are dropped past this many.
    private static let maxWaitingCandidates = 64
    /// How long an offer may go unanswered before a request for one sends it again.
    private static let offerAnswerWindow: Duration = .seconds(2)
}

// MARK: A partner that came back

extension CallMediaSession {
    /// The partner's offer or answer comes from a connection other than the one this phone is
    /// connected to, because its keys changed.
    private func isFromNewConnection(_ sdp: String) -> Bool {
        guard let current = peerConnection.remoteDescription else { return false }
        return CallSDP.fingerprint(in: current.sdp) != CallSDP.fingerprint(in: sdp)
    }

    /// Starts a new connection in place of one the partner's phone left.
    private func partnerReturned() {
        guard replaceConnection() else { return }
        CallStatsLog.note("the partner's phone offers a new connection, so this one starts a new one")
        onPartnerAway?()
        forgetPartnersUpload()
        onPartnerReturned?()
    }

    /// Starts a new connection with the same tracks. A connection that was up ends first, so the call shows
    /// "Reconnecting" until the new one is.
    private func replaceConnection() -> Bool {
        guard let replacement = try? Self.makePeerConnection(servers: servers, observer: observer) else { return false }
        let old = peerConnection
        (peerConnection, connectionServers) = (replacement, servers)
        old.close()
        if isConnected {
            isReplacingConnection = true
            connectionStateChanged(.disconnected)
            isReplacingConnection = false
        }
        remoteAudioTrack = nil
        isAttached = false
        // The other phone's new connection starts afresh.
        (partnerWantsLeanAudio, offeredRED, askedLeanAudio, isAskPending) = (false, nil, false, false)
        if role == .offerer {
            addTransceivers()
        }
        return true
    }
}

// MARK: Hiding this phone's address

extension CallMediaSession {
    /// This phone hides its address, but its connection is from before that.
    private var hasDirectConnection: Bool {
        servers.relayOnly
            && (!connectionServers.relayOnly || (servers.hasRelay && !connectionServers.hasRelay))
    }

    /// The person paused their location, so from now on their partner's phone gets no address of this one, in a
    /// message or in a packet from a network it joins later. A path that runs directly already uses it, and
    /// negotiating again keeps that path, so the call moves to the relay with a new connection. That one stays
    /// until the call ends.
    ///
    /// Without a relay a call that has connected goes on as it runs. Then this returns false, because the
    /// partner's phone still has the address the direct path uses. Call it again to try again.
    func hideAddress(newServers: () async throws -> CallIceServers) async -> Bool {
        servers = servers.throughRelayOnly
        guard hasDirectConnection || !servers.hasRelay else { return true }
        // A path it runs on stays, also one that comes up while this waits below. No other path but the relay can come.
        peerConnection.setConfiguration(Self.peerConfiguration(servers: servers))
        if !hasConnected, servers.hasRelay {
            work.yield(.moveToRelay)
        }
        if !servers.hasRelay, let new = try? await newServers() {
            // They can have shared again meanwhile. The credentials are kept, because the server gives out few.
            servers = CallIceServers(iceServers: new.iceServers, relayOnly: servers.relayOnly)
        }
        let answers = servers.hasRelay ? await CallRelayCheck.answers(servers) : false
        guard !Task.isCancelled else { return false }
        isRelaySilent = !answers
        guard answers || !hasConnected else {
            CallStatsLog.note("the relay doesn't answer, so the call keeps its path")
            return !hasDirectConnection
        }
        work.yield(.moveToRelay)
        return true
    }

    /// The person shares their location again. A call that never moved to the relay gets its other paths back, or it
    /// would end when it changes network while the relay is silent. One that moved stays there until it ends.
    func stopHidingAddress() {
        guard servers.relayOnly, !connectionServers.relayOnly else { return }
        servers = CallIceServers(iceServers: servers.iceServers, relayOnly: false)
        peerConnection.setConfiguration(Self.peerConfiguration(servers: servers))
    }

    private func moveToRelay() async {
        guard hasDirectConnection, replaceConnection() else { return }
        CallStatsLog.note("the person paused their location, so the call moves to the relay")
        saysStateOnceConnected = true
        switch role {
        case .offerer:
            queueOffer(.restart)
        case .answerer where isHeld:
            guard let heldOffer else { return }
            pendingCandidates = heldCandidates
            await acceptOffer(heldOffer.sdp, number: heldOffer.number)
        case .answerer:
            // Any build of the caller's phone offers when asked, and meets the new connection's keys in the answer.
            send(.restart)
        }
    }
}

// MARK: Answering

extension CallMediaSession {
    /// A ringing phone only takes the offer. Setting its answer would start the network checks
    /// and the encryption handshake with the caller, and the caller keeps only one early
    /// handshake, which could be the one from the partner's other ringing device.
    private func acceptOffer(_ sdp: String, number: Int) async {
        if isFromNewConnection(sdp) {
            partnerReturned()
        }
        // An older offer can come late through the caller's socket from before it reconnected.
        guard peerConnection.remoteDescription == nil || number >= offerNumber else { return }
        if isHeld {
            heldOffer = (sdp, number)
        }
        let ufrag = peerConnection.remoteDescription.flatMap { CallSDP.ufrag(in: $0.sdp) }
        let keepsPath = ufrag != nil && ufrag == CallSDP.ufrag(in: sdp)
        let offer = LKRTCSessionDescription(type: .offer, sdp: sdp)
        do {
            try await peerConnection.setRemoteDescription(offer)
        } catch {
            // The caller offers again when the connection does not come up. A connection that is
            // up stays, whatever the refused offer was.
            guard peerConnection.remoteDescription != nil, !isConnected else { return }
            // A caller's phone that took back its first offer, such as when this phone asked for
            // one just as it sent it, offers again with new media section ids. A connection that
            // answered the first offer refuses those ("The order of m-lines in subsequent offer
            // doesn't match"), so a new one takes the offer.
            partnerReturned()
            guard (try? await peerConnection.setRemoteDescription(offer)) != nil else { return }
        }
        (offerNumber, isAskPending) = (number, false)
        guard isAttached || attachAnswererTracks() else { return }
        if keepsPath {
            let codecs = CallSDP.listsRED(sdp) ? "" : ", no RED"
            CallStatsLog.note("took offer \(number), which keeps the network path\(codecs)")
        }
        await addPendingCandidates()
        if !isHeld {
            await sendAnswer()
        }
    }

    /// Answers the offer that waits, if one does.
    private func sendAnswer() async {
        guard peerConnection.signalingState == .haveRemoteOffer else { return }
        do {
            let answer = try await CallCodecs.withOpusDTX(peerConnection.answer(
                for: LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            ))
            try await peerConnection.setLocalDescription(answer)
            send(.answer(sdp: answer.sdp, number: offerNumber))
        } catch {
            // The caller offers again when the connection does not come up.
        }
    }
}

// MARK: Tracks

extension CallMediaSession {
    func setMuted(_ isMuted: Bool) {
        self.isMuted = isMuted
        applyMute()
        send(.muted(isMuted))
    }

    /// A muted person who shares their screen still sends the screen's sound, so then only the
    /// microphone goes quiet, when it reaches WebRTC on a mixer of its own (`CallScreenAudio`).
    /// Otherwise mute stops all of this phone's sound in the call.
    fileprivate func applyMute() {
        CallScreenAudio.shared.setMicrophoneMuted(isMuted)
        audioTrack.isEnabled = !isMuted || (screen.isSharing && CallScreenAudio.shared.mutesMicrophoneAlone)
    }

    /// The caller's first offer carries audio and every video section of `CallVideoRole`, both
    /// ways. The second camera's section exists from the start but has no track yet.
    private func addTransceivers() {
        let audioInit = LKRTCRtpTransceiverInit()
        audioInit.direction = .sendRecv
        audioInit.streamIds = [Self.streamID]
        if let transceiver = peerConnection.addTransceiver(with: audioTrack, init: audioInit) {
            CallCodecs.configure(transceiver, factory: CallMediaFactory.shared)
            remoteAudioTrack = transceiver.receiver.track as? LKRTCAudioTrack
        }

        let videoInit = LKRTCRtpTransceiverInit()
        videoInit.direction = .sendRecv
        videoInit.streamIds = [Self.streamID]
        guard let sections = CallVideoSections.add(to: peerConnection, init: videoInit) else { return }
        use(sections)
        setSendPlan()
    }

    /// The answering phone uses the transceivers the offer created, so nothing needs a new offer.
    /// Returns false for an offer whose video sections are not the table's.
    private func attachAnswererTracks() -> Bool {
        guard let sections = CallVideoSections(peerConnection.transceivers) else {
            CallStatsLog.note("the offer's video sections are not the table's, so this phone refuses it")
            return false
        }
        for transceiver in peerConnection.transceivers {
            transceiver.sender.streamIds = [Self.streamID]
            if transceiver.mediaType == .audio {
                transceiver.setDirection(.sendRecv, error: nil)
                CallCodecs.configure(transceiver, factory: CallMediaFactory.shared)
                transceiver.sender.track = audioTrack
                remoteAudioTrack = transceiver.receiver.track as? LKRTCAudioTrack
            }
        }
        use(sections)
        setSendPlan()
        return true
    }

    private func use(_ sections: CallVideoSections) {
        for (role, transceiver) in sections.transceivers {
            CallCodecs.configure(transceiver, factory: CallMediaFactory.shared)
            switch role {
            case let .camera(lane):
                cameras.use(transceiver, on: lane)
            case .screen:
                screen.use(transceiver, limits: screenLimits)
            }
        }
        isAttached = true
    }

    // MARK: Connection

    fileprivate func sendCandidate(_ candidate: CallIceCandidate) {
        send(.candidate(candidate))
    }

    fileprivate func receive(_ candidate: CallIceCandidate) async {
        let iceCandidate = LKRTCIceCandidate(
            sdp: candidate.sdp,
            sdpMLineIndex: candidate.sdpMLineIndex,
            sdpMid: candidate.sdpMid
        )
        if isHeld {
            heldCandidates = Array((heldCandidates + [iceCandidate]).suffix(Self.maxWaitingCandidates))
        }
        // A candidate can arrive before the description it belongs to, such as one from a new
        // connection on the partner's phone, and waits for it.
        let remote = peerConnection.remoteDescription
        let remoteUfrag = remote.flatMap { CallSDP.ufrag(in: $0.sdp) }
        let isForAnotherDescription = CallSDP.candidateUfrag(candidate.sdp).map { $0 != remoteUfrag } ?? false
        if remote == nil || peerConnection.signalingState == .haveLocalOffer || isForAnotherDescription {
            pendingCandidates = Array((pendingCandidates + [iceCandidate]).suffix(Self.maxWaitingCandidates))
        } else {
            try? await peerConnection.add(iceCandidate)
        }
    }

    fileprivate func connectionStateChanged(_ state: LKRTCPeerConnectionState) {
        switch state {
        case .connected:
            guard !isConnected else { return }
            (isConnected, hasConnected) = (true, true)
            if cameraPlan.mode != nil {
                startVideoEstimate(limits: cameraPlan.mainLimits)
            }
            statsLog.start(
                peerConnection,
                screenCaptured: { CallScreenCapture.captured },
                onFirstSound: { [weak self] in self?.onFirstSound?($0, $1) }
            ) { [weak self] sample in
                self?.availableBitsPerSecond = sample.availableOutgoingBitsPerSecond
                self?.onStatsSample?(sample)
                self?.checkSendingHealth(sample)
                self?.checkUplink(sample)
            }
            negotiatePlan()
            if saysStateOnceConnected {
                saysStateOnceConnected = false
                sendState()
            }
            onConnectionChange?(true)
        case .disconnected, .failed:
            guard isConnected else { return }
            isConnected = false
            statsLog.stop()
            // The call shows "Reconnecting" instead, and judges the new connection afresh.
            if health.isMineWeak {
                send(.connection(isWeak: false))
            }
            health = CallConnectionHealth()
            onWeakConnection?(nil)
            resetUplink()
            onConnectionChange?(false)
        default:
            break
        }
    }

    /// Every change to what the videos may do comes here: the person's camera choice, the phone's
    /// heat, a share, sleep mode and the partner's cameras. It plans the cameras (`CallCameraPolicy`) and
    /// limits the screen.
    func applyVideo() {
        let plan = CallCameraPolicy.plan(choice, CallCameraConditions(
            canRunBoth: cameras.pairTries.isSupported, hasPairFailed: cameras.pairTries.hasFailed,
            isSharingScreen: screen.isSharing, isSleepModeOn: sleep.isOn,
            heat: heat, isLowPowerMode: isLowPowerMode, fairStep: fairStep, partnerThermalCap: partnerThermalCap,
            uploadLimit: uploadLimit, shownByPartner: camerasShownByPartner, shownHere: shownHere.size,
            partnerSendsBoth: partnerSendsBoth, partnerStrip: partnerShapes.strip))
        if (plan.mode?.lenses.count ?? 0) > (cameraPlan.mode?.lenses.count ?? 0) {
            startVideoEstimate(limits: plan.mainLimits)
        }
        let previous = cameraPlan
        cameraPlan = plan
        updateFairEscalation(for: plan)
        if bothTurns.ownRuns(plan.mode?.isBoth == true) {
            send(.bothCameras(turn: bothTurns.own))
        }
        cameras.apply(plan)
        turnedChanged()
        shapeFrontCamera()
        screen.limit(to: screenLimits)
        narrowIfBlocked()
        guard plan != previous else { return }
        let back = plan.limits.back, front = plan.limits.front
        let mode = plan.mode.map { $0.isBoth ? "both with \($0.main) main" : "\($0.main) alone" } ?? "off"
        CallStatsLog.note("""
            cameras \(mode)\(plan.bothBlock.map { ", not both for \($0)" } ?? ""), \
            back \(back.maxBitsPerSecond / 1_000) kbps/\(back.maxFramesPerSecond) fps/\(back.scaleDown)x, \
            front \(front.maxBitsPerSecond / 1_000) kbps/\(front.maxFramesPerSecond) fps/\(front.scaleDown)x, \
            \(plan.capturesSmall ? "small" : "full") capture, heat \(heat)\(isLowPowerMode ? " (LPM)" : "")\
            \(partnerThermalCap ? ", partner capped" : "")\(partnerUploadIsWeak ? ", partner's upload weak" : ""), \
            shown \(camerasShownByPartner) on the partner's phone \
            and \(shownHere.size) here\(plan.partnerSendsBoth ? ", the partner sends both" : "")\
            , strip \(plan.partnerStrip), screen \(partnerShapes.screen.map { "\($0)" } ?? "unheard")
            """)
        reportCameras()
    }

    /// If dual cameras stay in `CallHeat.fair` without cooling back to `.normal`, escalate after a short window
    /// from dropping only the front camera to dropping the back camera to 720p@24 as well.
    private static let fairEscalationDelay: Duration = .seconds(45)

    private func updateFairEscalation(for plan: CallCameraPlan) {
        guard heat == .fair, plan.mode?.isBoth == true else {
            fairEscalation?.cancel()
            fairEscalation = nil
            if heat == .normal || plan.mode?.isBoth != true {
                fairStep = .first
            }
            return
        }
        guard fairStep == .first, fairEscalation == nil else { return }
        fairEscalation = Task { [weak self] in
            try? await Task.sleep(for: Self.fairEscalationDelay)
            guard let self, !Task.isCancelled, self.heat == .fair else { return }
            self.fairEscalation = nil
            self.fairStep = .second
            self.applyVideo()
        }
    }

    /// A lasting block narrows the person's choice of both to the camera that runs (`CallCameraChoice.narrow`).
    private func narrowIfBlocked() {
        if choice.mode.isBoth, let block = cameraPlan.bothBlock, block.lasts {
            onBothCamerasBlocked?(block)
        }
    }

    /// A lone camera here shows in the partner's strip while the partner sends both (`CallCameraPlan.crop`).
    private func partnerCamerasHeard(_ sending: CallCameraSending) {
        onPartnerCameras?(sending)
        guard sending.sendsBoth != partnerSendsBoth else { return }
        partnerSendsBoth = sending.sendsBoth
        applyVideo()
    }

    private func partnerHoldHeard(_ isTurned: Bool, shapes: CallScreenShapes) {
        guard isTurned != partnerIsTurned || shapes != partnerShapes else { return }
        (partnerIsTurned, partnerShapes) = (isTurned, shapes)
        onHolds?(self.isTurned, isTurned)
        applyVideo()
    }

    /// The call screen or its strip changed shape, such as when the screen turns or its window resizes. The
    /// partner shows their second picture in the strip too (`CallCameraCrop.strip`), and their lone square
    /// front camera sends the screen's shape (`CallFrameShape`).
    func setScreenShapes(_ shapes: CallScreenShapes) {
        guard shapes != self.shapes else { return }
        self.shapes = shapes
        CallStatsLog.note("strip shape \(shapes.strip) and screen \(shapes.screen.map { "\($0)" } ?? "none") sent")
        sendHold()
    }

    func setFramingForPartner(_ framing: CallCameraFraming?) {
        guard framing != framingForPartner else { return }
        framingForPartner = framing
        send(.framing(framing))
    }

    private func sendHold() {
        send(.hold(isTurned: isTurned, shapes: shapes))
    }

    private func heldChanged(_ held: CallHeldSideways) {
        self.held = held
        turnedChanged()
        shapeFrontCamera()
    }

    /// The main camera's hold changed, which the partner's screen shapes its strip by
    /// (`CallTileArrangement.stripShape`).
    private func turnedChanged() {
        let isTurned = held.of(cameraPlan.mode?.main ?? .front)
        guard isTurned != self.isTurned else { return }
        self.isTurned = isTurned
        sendHold()
        onHolds?(isTurned, partnerIsTurned)
    }

    /// The square front camera sends the shape the partner's screen shows it in: its crop's, which every view
    /// shows it in (`CallCameraPlan.crop`), or alone the partner's whole screen, and until the partner's screen
    /// has said, the 16:9 picture of how this phone is held. Its frames turn as the person looks at the screen.
    private func shapeFrontCamera() {
        let sideways = held.person
        let shape = cameraPlan.crop(of: .front)?.aspectRatio(sideways: sideways)
            ?? partnerShapes.screen ?? (sideways ? 16 / 9 : 9 / 16)
        cameras.setFrontShape(shape, sideways: sideways)
    }

    private func reportCameras() {
        onLocalCameras?(CallLocalCameras(
            plan: cameraPlan, sending: cameras.sending, lenses: cameras.lenses, planned: cameras.planned))
    }

    /// A video that starts sending would otherwise start from WebRTC's estimate after voice alone. A weak upload
    /// gets no lift, because WebRTC would send the lifted rate into a network that carries a fraction of it.
    private func startVideoEstimate(limits: CallVideoLimits) {
        guard !uplink.isWeak else { return }
        let (connection, available) = (peerConnection, availableBitsPerSecond)
        CallSenders.change("the video estimate") {
            CallCodecs.startVideoEstimate(connection, available: available, limits: limits)
        }
    }

    private var uploadLimit: CallVideoLimits? {
        CallVideoLimits.forUploads(trial: sendPlan.videoLimit, partnerUploadIsWeak: partnerUploadIsWeak)
    }

    private var screenLimits: CallVideoLimits {
        uploadLimit.map { .screen(heat: heat).capped(by: $0) } ?? .screen(heat: heat)
    }

    private func checkSendingHealth(_ sample: CallStatsSample) {
        guard health.add(sample, partnerUploadIsWeak: partnerUploadIsWeak) else { return }
        CallStatsLog.note("this phone's sending reaches the partner \(health.isMineWeak ? "badly" : "well")")
        send(.connection(isWeak: health.isMineWeak))
        onWeakConnection?(health.weakSide)
    }

    private func networkChanged(_ path: NWPath) {
        let interface = path.availableInterfaces.first?.type
        defer { lastInterface = interface }
        // The first update is the network the call started on.
        guard pathMonitorHasReported, path.status == .satisfied, interface != lastInterface else {
            pathMonitorHasReported = true
            return
        }
        onNetworkChange?()
        restart()
    }

    // MARK: Cameras and heat

    func setCamera(_ choice: CallCameraChoice) {
        guard choice != self.choice else { return }
        let asksForBoth = choice.isOn && choice.mode.isBoth
        if asksForBoth, !(self.choice.isOn && self.choice.mode.isBoth) {
            cameras.askedForBoth()
        }
        self.choice = choice
        shownHere.cameraTurned(on: choice.isOn)
        CallCameraTrace.shared.watch("cameras asked for \(choice.isOn ? "\(choice.mode)" : "off")")
        CallCameraTrace.shared.step("plan and apply the cameras") { applyVideo() }
        followShownHere()
    }

    /// Returns the zoom the back camera took, or nil when it is not running.
    func setBackCameraZoom(_ factor: Double) -> Double? {
        cameras.setZoom(factor)
    }

    /// Focuses the camera the main lane sends on `point` in its frame (`CallCameras.focus`).
    func focusCamera(at point: CGPoint) -> Bool {
        cameras.focus(at: point)
    }

    /// Lowers or restores what the video sends as the phone heats up, cools down or toggles Low Power Mode,
    /// and asks the partner to cap their video while this phone is warm or hot.
    func setPower(heat: CallHeat, isLowPowerMode: Bool) {
        guard heat != self.heat || isLowPowerMode != self.isLowPowerMode else { return }
        self.heat = heat
        self.isLowPowerMode = isLowPowerMode
        let wantsCap = heat >= .warm
        if wantsCap != sendsThermalCap {
            sendsThermalCap = wantsCap
            send(.thermalCap(wantsCap))
        }
        applyVideo()
    }

    /// How big this phone shows each camera. The partner's phone hears about theirs, and this phone's
    /// own cameras follow their own size at once.
    func setCamerasShown(_ shown: CallCamerasShown) {
        let old = camerasShown
        camerasShown = shown
        if shown.partner != old.partner {
            send(.shown(shown.partner))
        }
        if shown.own != old.own {
            if shownHere.show(shown.own) {
                applyVideo()
            }
            followShownHere()
        }
    }

    /// Shrinks what the own cameras capture once the call screen has shown them small for
    /// `CallShownHere.shrinkDelay`.
    private func followShownHere() {
        guard shownHere.waitsToShrink else {
            ownShrink?.cancel()
            ownShrink = nil
            return
        }
        guard ownShrink == nil else { return }
        ownShrink = Task { [weak self] in
            try? await Task.sleep(for: CallShownHere.shrinkDelay)
            guard let self, !Task.isCancelled else { return }
            ownShrink = nil
            if shownHere.shrink() {
                applyVideo()
            }
        }
    }

    /// Going large applies at once. Going small waits until the partner's phone has shown the
    /// cameras small for `shrinkDelay`, because each change of size restarts them.
    private func followShownByPartner(_ size: CallShownSize) {
        switch size {
        case .large:
            camerasShrink?.cancel()
            camerasShrink = nil
            guard camerasShownByPartner == .small else { return }
            camerasShownByPartner = .large
            applyVideo()
        case .small:
            guard camerasShownByPartner == .large, camerasShrink == nil else { return }
            camerasShrink = Task { [weak self] in
                try? await Task.sleep(for: Self.shrinkDelay)
                guard let self, !Task.isCancelled else { return }
                camerasShrink = nil
                camerasShownByPartner = .small
                applyVideo()
            }
        }
    }

    /// Ten seconds covers a look at another screen and back. A phone heats up over minutes, so a few
    /// more seconds at full size cost little.
    private static let shrinkDelay: Duration = .seconds(10)

    /// Tells the partner's phone this person took a photo of its video, or a screenshot while its
    /// shared screen showed here.
    func sendCapture(_ capture: CallCapture) {
        send(.capture(capture))
    }

    /// Sends the partner a heart.
    func sendHeart() {
        send(.heart)
    }

    /// Tells the partner this person opened `together`.
    func sendTogether(_ together: CallTogether, turn: Int?) {
        send(.together(together, turn: turn))
    }

    /// Takes sleep mode as the engine now has it. The camera goes to sleep mode's limits or back to
    /// the usual ones, and the partner's phone hears the mode, and this phone's rest while it is on.
    func setSleep(_ sleep: CallSleep) {
        let turned = sleep.isOn != self.sleep.isOn
        self.sleep = sleep
        if turned {
            applyVideo()
        }
        sendSleepState()
    }

    /// Tells the partner's phone this phone's rest changed.
    func sendRest(_ sleep: CallSleep) {
        self.sleep = sleep
        send(.rest(sleep.rest, counter: sleep.restCounter))
    }

    /// Nothing to say in a call that never used sleep mode. The relay's reconnect every 10
    /// minutes changes neither phone's state, so each only says its own again.
    fileprivate func sendSleepState() {
        guard sleep.mode.version > 0 else { return }
        send(.sleep(CallSleepWire(sleep.mode, at: .now)))
        if sleep.isOn {
            send(.rest(sleep.rest, counter: sleep.restCounter))
        }
    }
}

// MARK: Flashlight

extension CallMediaSession {
    /// The back camera's zoom and flashlight once it sends, and nil while it doesn't
    /// (`CallCameraMedia.onBackCamera`).
    var onBackCamera: ((CallBackCamera?) -> Void)? {
        get { cameras.onBackCamera }
        set { cameras.onBackCamera = newValue }
    }

    /// The back camera's flashlight went on or off (`CallCameras.onTorchChange`).
    var onBackCameraTorch: ((Bool) -> Void)? {
        get { cameras.onTorchChange }
        set { cameras.onTorchChange = newValue }
    }

    /// The back camera's flashlight didn't turn on (`CallCameras.onTorchFailed`).
    var onBackCameraTorchFailed: (() -> Void)? {
        get { cameras.onTorchFailed }
        set { cameras.onTorchFailed = newValue }
    }

    func setBackCameraTorch(_ isOn: Bool) {
        cameras.setTorch(isOn)
    }

    /// The effects iOS draws on a camera (`CallCameras.onEffects`).
    var onCameraEffects: ((CallCameraEffects) -> Void)? {
        get { cameras.onEffects }
        set { cameras.onEffects = newValue }
    }
}

// MARK: Screen sharing

extension CallMediaSession {
    /// Shows the system's picker. Sharing starts once the person picks there (`onScreenShare`).
    func startScreenShare() {
        screen.start()
    }

    /// Stops the share, and says `notice` about it when one ran.
    func stopScreenShare(notice: CallShareNotice? = nil) {
        screen.stop(notice: notice)
    }

    fileprivate func watchScreen() {
        screen.onShareChange = { [weak self] share, notice in self?.screenShareChanged(share, notice: notice) }
        // A share's sound keeps the muted person's track on, so mute must hear where the microphone went.
        CallScreenAudio.shared.onInputConnected { [weak self] in
            Task { @MainActor in self?.applyMute() }
        }
        screen.onSideways = { [weak self] sideways in self?.shareSidewaysChanged(sideways) }
    }

    /// The cameras, the limits and the partner follow only a share that turns on or off, not one
    /// that is starting or failed to.
    ///
    /// The screen joins the call once its capture runs, so the estimate lifts as the person picks
    /// what to share, and the capture's start gives WebRTC time to take it before the first frame.
    fileprivate func screenShareChanged(_ share: CallScreenShare, notice: CallShareNotice?) {
        if share == .starting {
            // The capture reports again from its first frame (`CallScreenCapture.picked`).
            shareSideways = CallShareSideways()
            startVideoEstimate(limits: screenLimits)
        }
        if (shareTurns.own != nil) != screen.isSharing {
            applyVideo()
            applyMute()
            if screen.isSharing {
                shareTurns.startOwn()
            } else {
                shareTurns.stopOwn()
                shareSideways = CallShareSideways()
            }
            sendScreen()
        }
        onScreenShare?(share, notice)
    }

    fileprivate func shareSidewaysChanged(_ sideways: CallShareSideways) {
        guard sideways != shareSideways else { return }
        shareSideways = sideways
        if shareTurns.own != nil { sendScreen() }
    }

    private func sendScreen() {
        send(.screen(turn: shareTurns.own, sideways: shareSideways))
    }
}

nonisolated enum CallMediaError: Error {
    case couldNotCreateConnection
}

/// WebRTC calls its delegate on its own thread. This moves each event to the main thread.
private nonisolated final class PeerConnectionObserver: NSObject, LKRTCPeerConnectionDelegate, @unchecked Sendable {
    /// Set and read on the main thread only.
    nonisolated(unsafe) weak var session: CallMediaSession?

    func peerConnection(_ peerConnection: LKRTCPeerConnection, didGenerate candidate: LKRTCIceCandidate) {
        let value = CallIceCandidate(
            sdp: candidate.sdp,
            sdpMid: candidate.sdpMid,
            sdpMLineIndex: candidate.sdpMLineIndex
        )
        onMain(peerConnection) { $0.sendCandidate(value) }
    }

    func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCPeerConnectionState) {
        onMain(peerConnection) { $0.connectionStateChanged(newState) }
    }

    /// Drops what a connection the session replaced still reports.
    private func onMain(_ connection: LKRTCPeerConnection, _ body: @escaping @MainActor (CallMediaSession) -> Void) {
        DispatchQueue.main.async { [weak connection] in
            MainActor.assumeIsolated {
                if let session = self.session, let connection, session.peerConnection === connection {
                    body(session)
                }
            }
        }
    }

    func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange stateChanged: LKRTCSignalingState) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didAdd stream: LKRTCMediaStream) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove stream: LKRTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: LKRTCPeerConnection) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceConnectionState) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceGatheringState) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove candidates: [LKRTCIceCandidate]) {}
    func peerConnection(_ peerConnection: LKRTCPeerConnection, didOpen dataChannel: LKRTCDataChannel) {}
}
