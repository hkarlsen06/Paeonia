import Foundation
@preconcurrency import LiveKitWebRTC

/// Screen sharing in both directions. `docs/features/calling.md` has the decisions.
extension CallEngine {
    /// How long the call shows a `CallShareNotice`.
    static let shareNoticeLinger: Duration = .seconds(4)

    func startScreenShare() {
        guard let run, !run.isFinished else { return }
        showShareNotice(nil, in: run)
        // Someone who shares their screen is awake.
        setSleepMode(false)
        run.media?.startScreenShare()
    }

    func stopScreenShare() {
        run?.media?.stopScreenShare()
    }

    func watchScreens(of media: CallMediaSession, in run: CallRun) {
        media.onPartnerScreen = { [weak self, weak run] isOn, sideways in
            guard let self, let run else { return }
            partnerScreenChanged(isOn, sideways: sideways, in: run)
        }
        media.onScreenShare = { [weak self, weak run] share, notice in
            guard let self, let run else { return }
            screenShareChanged(share, notice: notice, in: run)
        }
    }

    /// This phone's share is starting, on or off, from the call screen, the system's indicator, the partner's
    /// share or the end of the call, with what the call says about a share that ended or did not start.
    func screenShareChanged(_ share: CallScreenShare, notice: CallShareNotice?, in run: CallRun) {
        guard run === self.run, let center, let session = center.session, !run.isFinished else { return }
        if let notice { showShareNotice(notice, in: run) }
        guard session.screenShare != share else { return }
        let wasSharing = session.isSharingScreen
        center.session?.screenShare = share
        followQuiet(in: run)
        guard wasSharing != (share == .on) else { return }
        // The person looks at the screen they share, so the sound leaves the earpiece.
        if share == .on, CallAudio.currentRoute() == .receiver {
            CallAudio.useSpeaker(true)
            refreshAudioRoute()
        }
        reportCapabilities(of: run)
    }

    /// Turns the partner's shared screen as their phone lies, or back (`CallSharedScreenTurn`).
    func turnSharedScreen() {
        changeSharedScreenTurn { $0.toggle() }
    }

    func partnerScreenChanged(_ isOn: Bool, sideways: CallShareSideways, in run: CallRun) {
        guard run === self.run, let center else { return }
        changeSharedScreenTurn { $0.heard(sideways) }
        guard center.session?.isPartnerSharingScreen != isOn else { return }
        center.session?.isPartnerSharingScreen = isOn
        followQuiet(in: run)
        // The partner's phone sends its last frame again every second while their screen is still,
        // so frames that stop for longer mean the stream stalled.
        partnerScreen.watchForStalls(isOn, shortestStall: CallFrameGaps.stillScreenMinStall)
        updatePictureInPicture()
        updateLocalFrameSync()
        if !isOn {
            // The next share may have another shape, and must not open on this one's last frame.
            partnerScreen.clear()
            center.session?.partnerScreenAspectRatio = nil
            // This person's own share that took over says nothing, because their screen is what shows now.
            if center.session?.screenShare == .off { showShareNotice(.partnerStopped, in: run) }
        }
        reportCapabilities(of: run)
    }

    /// Shows `notice`, or none, in place of the one before. It shows for `shareNoticeLinger` once the dark sleep
    /// screen no longer covers the call, so one that sleep mode caused is still read.
    private func showShareNotice(_ notice: CallShareNotice?, in run: CallRun) {
        guard run === self.run, !run.isFinished, let center, center.session != nil else { return }
        center.session?.shareNotice = notice
        run.shareNotice?.cancel()
        run.shareNotice = nil
        guard notice != nil else { return }
        run.shareNotice = Task { [weak self, weak run] in
            for await isAsleep in Observations({ center.session?.sleep.isAsleepHere == true }) where !isAsleep {
                break
            }
            try? await Task.sleep(for: Self.shareNoticeLinger)
            guard !Task.isCancelled, let self, let run else { return }
            showShareNotice(nil, in: run)
        }
    }

    /// The feed turns the frames, so the stage, photos and Picture in Picture follow its frame size.
    private func changeSharedScreenTurn(_ change: (inout CallSharedScreenTurn) -> Void) {
        guard var turn = center?.session?.partnerScreenTurn else { return }
        change(&turn)
        center?.session?.partnerScreenTurn = turn
        partnerScreen.turnFrames(by: turn.shown.sharedScreenRotation)
    }

    func partnerScreenStallChanged(_ isStalled: Bool) {
        guard let center, center.session?.isPartnerScreenStalled != isStalled else { return }
        center.session?.isPartnerScreenStalled = isStalled
    }

    /// The partner's shared screen changed shape, such as when they turn their phone.
    func partnerScreenSizeChanged(_ size: CGSize) {
        pictureInPicture.setScreenSize(size)
        guard size.width > 0, size.height > 0, let center, center.session != nil else { return }
        let ratio = size.width / size.height
        if let current = center.session?.partnerScreenAspectRatio, abs(current - ratio) < 0.01 { return }
        center.session?.partnerScreenAspectRatio = ratio
    }
}

private extension CallTurn {
    /// What stands upright a picture of a screen drawn sideways on a phone turned this way. The picture keeps
    /// the phone's upright shape, and the app turns inside it.
    var sharedScreenRotation: LKRTCVideoRotation {
        switch self {
        case .none: ._0
        case .left: ._270
        case .right: ._90
        }
    }
}
