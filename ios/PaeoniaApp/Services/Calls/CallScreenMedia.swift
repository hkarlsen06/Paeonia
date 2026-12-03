@preconcurrency import LiveKitWebRTC

/// The shared screens in a call's media, both on the screen's transceiver: this phone's screen,
/// which sends while the person shares it, and the partner's, which shows in `partnerFeed`. The
/// partner's screen shows on the simulator too, where this phone cannot share.
final class CallScreenMedia {
    /// Each change to this phone's share, with what the call says about it (`CallScreenCapture.onShareChange`),
    /// after `isSharing` follows it.
    var onShareChange: ((CallScreenShare, CallShareNotice?) -> Void)?
    /// This phone's screen sends.
    private(set) var isSharing = false
    /// Each change in how this phone lies from the screen it shares (`CallScreenCapture.onSideways`).
    var onSideways: ((CallShareSideways) -> Void)? {
        get { capture.onSideways }
        set { capture.onSideways = newValue }
    }

    private let track: LKRTCVideoTrack
    private let capture: CallScreenCapture
    private let partnerFeed: CallVideoFeed
    private var transceiver: LKRTCRtpTransceiver?
    private var partnerTrack: LKRTCVideoTrack?

    init(factory: LKRTCPeerConnectionFactory, partnerFeed: CallVideoFeed) {
        let source = CallCodecs.screenSource(from: factory)
        track = factory.videoTrack(with: source, trackId: "screen")
        capture = CallScreenCapture(source: source)
        self.partnerFeed = partnerFeed
        capture.onShareChange = { [weak self] share, notice in self?.shareChanged(share, notice: notice) }
    }

    /// Also takes the transceiver of a connection that replaced the call's first one.
    func use(_ transceiver: LKRTCRtpTransceiver, limits: CallVideoLimits) {
        partnerTrack?.remove(partnerFeed)
        self.transceiver = transceiver
        transceiver.sender.track = isSharing ? track : nil
        limit(to: limits)
        partnerTrack = transceiver.receiver.track as? LKRTCVideoTrack
        partnerTrack?.add(partnerFeed)
    }

    /// Shows the system's picker. Sharing starts once the person picks there.
    func start() {
        capture.start()
    }

    /// Stops the share, and says `notice` about it when one ran.
    func stop(notice: CallShareNotice? = nil) {
        capture.stop(notice: notice)
    }

    /// How the phone lies changed, which a shared screen that stays still must tell the partner too.
    func holdChanged() {
        capture.holdChanged()
    }

    func limit(to limits: CallVideoLimits) {
        capture.setMaxFramesPerSecond(limits.maxFramesPerSecond)
        if let transceiver {
            CallSenders.change("the screen's limits") { CallCodecs.limitScreen(transceiver.sender, to: limits) }
        }
    }

    func close() {
        capture.stop()
        partnerTrack?.remove(partnerFeed)
    }

    private func shareChanged(_ share: CallScreenShare, notice: CallShareNotice?) {
        if isSharing != (share == .on) {
            isSharing = share == .on
            if let transceiver {
                let track = isSharing ? track : nil
                CallSenders.change("the screen's track") { transceiver.sender.track = track }
            }
        }
        onShareChange?(share, notice)
    }
}
