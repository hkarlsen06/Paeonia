@preconcurrency import LiveKitWebRTC

/// The cameras in a call's media, on the two camera lanes: each lane's track, which also draws
/// this person's own picture of that lane in `localFeeds`, and what the partner sends on it, in
/// `partnerFeeds`. It puts each camera plan's lenses on the lanes (`CallByLane.assigning`), runs
/// them (`CallCameras`), and says what each lane sends (`CallCameraSending`).
final class CallCameraMedia {
    /// What the partner hears of this phone's cameras changed (`CallLocalCameras.staged`), from the tap that
    /// changed the plan. The relay's `camera` message says it.
    var onStaged: ((CallCameraSending) -> Void)?
    /// The back camera's zoom and flashlight once it sends, and nil while it doesn't.
    var onBackCamera: ((CallBackCamera?) -> Void)?
    /// What the lanes send or the lens whose frames each carries changed, such as when the lens of a lone
    /// camera starts after a flip.
    var onChange: (() -> Void)?
    private(set) var sending = CallCameraSending.off
    private(set) var staged = CallCameraSending.off
    /// Whether the pair may run now (`CallCameras.onPairFailed`).
    private(set) var pairTries: CallPairTries
    /// `pairTries` changed, so the plan should narrow to the main camera or try both again.
    var onPairTriesChange: (() -> Void)?
    /// The camera that ran alone failed (`CallCameras.onAloneFailed`), so the person's camera should
    /// turn off.
    var onAloneFailed: (() -> Void)? {
        get { cameras.onAloneFailed }
        set { cameras.onAloneFailed = newValue }
    }
    /// The lens whose frames each lane carries (`CallLocalCameras.lenses`).
    private(set) var lenses = CallByLane<CallCameraLens?>(repeating: nil)
    /// The lens the plan puts on each lane (`CallLocalCameras.planned`).
    var planned: CallByLane<CallCameraLens?> {
        lanes.map(\.planned)
    }
    /// A weak upload paused the cameras' sending (`CallUplink`), so they count as paused, as for an interruption.
    var isPausedByUplink = false {
        didSet {
            if isPausedByUplink != oldValue { update() }
        }
    }

    private let tracks: CallByLane<LKRTCVideoTrack>
    private let hardware: any CallCaptureHardware
    private let cameras: CallCameras
    private let localFeeds: CallByLane<CallVideoFeed>
    private let partnerFeeds: CallByLane<CallVideoFeed>
    private var transceivers = CallByLane<LKRTCRtpTransceiver?>(repeating: nil)
    private var partnerTracks = CallByLane<LKRTCVideoTrack?>(repeating: nil)
    private var lanes = CallByLane(repeating: CallOwnLane())
    private var plan = CallCameraPlan.off
    private var capture = CallCapturePlan.off
    private(set) var isInterrupted = false
    private var isBackCameraSending = false
    /// The pair's own try after its newest failure (`retryPair`).
    private var retry: CallCaptureTimer?

    init(
        factory: LKRTCPeerConnectionFactory,
        localFeeds: CallByLane<CallVideoFeed>,
        partnerFeeds: CallByLane<CallVideoFeed>,
        hardware makeHardware: @MainActor (CallByLane<LKRTCVideoSource>) -> any CallCaptureHardware
            = CallLiveCapture.init
    ) {
        let sources = CallByLane { _ in factory.videoSource() }
        tracks = CallByLane { lane in factory.videoTrack(with: sources[lane], trackId: "camera-\(lane)") }
        hardware = makeHardware(sources)
        pairTries = CallPairTries(isSupported: hardware.canRunBoth)
        cameras = CallCameras(hardware: hardware)
        self.localFeeds = localFeeds
        self.partnerFeeds = partnerFeeds
        for lane in CallCameraLane.allCases {
            tracks[lane].add(localFeeds[lane])
        }
        cameras.onStarted = { [weak self] lane, lens, backCamera in self?.started(lane, lens, backCamera) }
        cameras.onPairFailed = { [weak self] hasFormat in
            guard let self else { return }
            // Both cameras stopped, so the main one sends again only from its new first frame.
            for lane in CallCameraLane.allCases where lanes[lane].sending != nil {
                lanes[lane].sending = nil
                localFeeds[lane].cameraWillStart()
            }
            cancelRetry()
            if pairTries.failed(hasFormat: hasFormat) {
                retryPair()
            }
            onPairTriesChange?()
        }
        cameras.onPairRan = { [weak self] in self?.pairTries.ran() }
        cameras.onInterruption = { [weak self] isInterrupted in
            self?.isInterrupted = isInterrupted
            self?.update()
        }
    }

    /// Also takes the transceiver of a connection that replaced the call's first one.
    func use(_ transceiver: LKRTCRtpTransceiver, on lane: CallCameraLane) {
        partnerTracks[lane]?.remove(partnerFeeds[lane])
        transceivers[lane] = transceiver
        transceiver.sender.track = lanes[lane].planned == nil ? nil : tracks[lane]
        let lens = lanes[lane].planned ?? .front
        CallCodecs.limitVideo(transceiver.sender, to: plan.limits[lens])
        partnerTracks[lane] = transceiver.receiver.track as? LKRTCVideoTrack
        partnerTracks[lane]?.add(partnerFeeds[lane])
    }

    /// Runs the cameras of `plan`.
    func apply(_ plan: CallCameraPlan) {
        self.plan = plan
        let assigned = lanes.map(\.planned).assigning(plan.mode)
        for lane in CallCameraLane.allCases where assigned[lane] != lanes[lane].planned {
            if assigned[lane] == nil {
                lanes[lane] = CallOwnLane()
                // A photo shows a camera only while it sends, so its last frames can go. The views keep
                // theirs while the stage still draws the camera leaving.
                localFeeds[lane].forgetLatestFrame(keepingViews: true)
            } else {
                // The picture keeps the old camera's last frame and mirroring until the new one
                // sends, so a flip never shows the old picture mirrored the new way.
                localFeeds[lane].cameraWillStart()
                lanes[lane].planned = assigned[lane]
            }
            if let transceiver = transceivers[lane] {
                let track = assigned[lane] == nil ? nil : tracks[lane]
                CallSenders.change("the \(lane) camera lane's track") { transceiver.sender.track = track }
            }
        }
        let maxFramesPerSecond = CallByLane<Int> { lane in
            // A paused front lane kept alive for face tracking drops to 10 fps until resumed.
            assigned[lane].map { plan.limits[$0].maxFramesPerSecond } ?? 10
        }
        capture = CallCapturePlan(
            lanes: assigned, isSmall: plan.capturesSmall, holdsBoth: plan.holdsBoth,
            maxFramesPerSecond: maxFramesPerSecond)
        cameras.run(capture)
        let (senders, limits) = (transceivers, plan.limits)
        CallSenders.change("the camera lanes' limits") {
            for lane in CallCameraLane.allCases {
                if let sender = senders[lane]?.sender, let lens = assigned[lane] {
                    CallCodecs.limitVideo(sender, to: limits[lens])
                }
            }
        }
        update()
    }

    /// The person asked for both cameras again, so a pair that failed tries again.
    func askedForBoth() {
        cancelRetry()
        pairTries.askedForBoth()
    }

    /// After the main camera alone has had time to start, so the try does not pile onto its start.
    private static let retryDelay: Duration = .seconds(3)

    private func retryPair() {
        retry = hardware.after(Self.retryDelay) { [weak self] in
            guard let self else { return }
            retry = nil
            pairTries.retry()
            onPairTriesChange?()
        }
    }

    /// A retry belongs to the failure that started it, so a later failure or ask replaces it.
    private func cancelRetry() {
        retry?.cancel()
        retry = nil
    }

    func close() {
        cancelRetry()
        cameras.stop()
        for lane in CallCameraLane.allCases {
            tracks[lane].remove(localFeeds[lane])
            partnerTracks[lane]?.remove(partnerFeeds[lane])
        }
    }

    func setZoom(_ factor: Double) -> Double? {
        cameras.setZoom(factor)
    }

    func setTorch(_ isOn: Bool) {
        cameras.setTorch(isOn)
    }

    func setFrontShape(_ aspectRatio: CGFloat, sideways: Bool) {
        cameras.setFrontShape(aspectRatio, sideways: sideways)
    }

    /// Focuses the camera of the main lane, the one this person's stage shows, on `point` in its
    /// frame (`CallCameras.focus`).
    func focus(at point: CGPoint) -> Bool {
        guard let lens = lanes[sending.main].sending else { return false }
        return cameras.focus(lens, at: point)
    }

    /// The back camera's flashlight went on or off (`CallCameras.onTorchChange`).
    var onTorchChange: ((Bool) -> Void)? {
        get { cameras.onTorchChange }
        set { cameras.onTorchChange = newValue }
    }

    /// A lone camera's restart at a new size failed, so it runs at its old size (`CallCameras.onSizeKept`).
    var onSizeKept: (() -> Void)? {
        get { cameras.onSizeKept }
        set { cameras.onSizeKept = newValue }
    }

    /// The back camera's flashlight didn't turn on (`CallCameras.onTorchFailed`).
    var onTorchFailed: (() -> Void)? {
        get { cameras.onTorchFailed }
        set { cameras.onTorchFailed = newValue }
    }

    /// The effects iOS draws on a camera (`CallCameras.onEffects`).
    var onEffects: ((CallCameraEffects) -> Void)? {
        get { cameras.onEffects }
        set { cameras.onEffects = newValue }
    }

    /// The start in `init`'s first plan reports after the engine has set `onBackCamera`, because the
    /// cameras report from a later turn of the main queue.
    private func started(_ lane: CallCameraLane, _ lens: CallCameraLens, _ backCamera: CallBackCamera?) {
        guard lanes[lane].planned == lens else { return }
        lanes[lane].sending = lens
        localFeeds[lane].cameraStarted(isMirrored: lens == .front)
        if lens == .back {
            isBackCameraSending = true
            onBackCamera?(backCamera)
        }
        update()
    }

    private func update() {
        let isBackSending = lanes.firstLane { $0.planned == .back && $0.sending == .back } != nil
        if isBackCameraSending, !isBackSending {
            onBackCamera?(nil)
        }
        isBackCameraSending = isBackSending
        let sending = CallCameraSending(
            lanes: lanes, main: plan.mode?.main, isPaused: isInterrupted || isPausedByUplink)
        let lenses = lanes.map(\.sending)
        var staged = CallLocalCameras(plan: plan, sending: sending, lenses: lenses, planned: planned).staged
        staged.anyShape = hardware.frontTakesAnyShape ? planned.firstLane { $0 == .front } : nil
        let changed = sending != self.sending || lenses != self.lenses
        (self.sending, self.lenses) = (sending, lenses)
        if staged != self.staged {
            self.staged = staged
            onStaged?(staged)
        }
        if changed { onChange?() }
    }
}
