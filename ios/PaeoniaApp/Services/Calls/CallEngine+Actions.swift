import Foundation
import UIKit

/// What the call screens ask for, and the call state they show.
extension CallEngine: CallEngineActions {
    func startCall(video: Bool, callBackPartnerID: UUID?, isStillWanted: @escaping @MainActor () -> Bool) {
        Task { await startOutgoing(callBackPartnerID: callBackPartnerID, video: video, isStillWanted: isStillWanted) }
    }

    /// Joins the call through the system, as its own Answer button does. The system's join has no
    /// video flag, so the camera turns on after the answer, and only for `withVideo`.
    func answer(withVideo: Bool) {
        guard let run, !run.isFinished else { return }
        run.answersWithVideo = withVideo
        // The answer button is in the app, so the phone is unlocked.
        run.quality.noteAnswer(at: .now, onLockedPhone: false)
        requestSystem { try await $0.requestJoin(run.conversationID) } ifRefused: { [weak self] in
            self?.send(.failed(.other), to: run)
        }
    }

    func decline() {
        end()
    }

    func end() {
        guard let run, !run.isFinished else { return }
        run.isEndingInApp = true
        requestSystem { try await $0.requestEnd(run.conversationID) } ifRefused: { [weak self] in
            self?.send(.hangUp, to: run)
        }
    }

    func setMuted(_ isMuted: Bool) {
        guard let run, !run.isFinished else { return }
        requestSystem { try await $0.requestMute(run.conversationID, isMuted: isMuted) } ifRefused: { [weak self] in
            self?.applyMute(isMuted, in: run)
        }
    }

    func toggleSpeaker() {
        guard !isIdle else { return }
        CallAudio.useSpeaker(CallAudio.currentRoute() != .speaker)
        refreshAudioRoute()
    }

    func setCameraOn(_ isOn: Bool) {
        guard let run, !run.isFinished else { return }
        Task {
            if isOn {
                guard await CallAudio.cameraAllowed() else { return showCameraNotice(.denied, in: run) }
            }
            turnCamera(isOn, in: run)
        }
    }

    /// Also turns off a camera that failed to start (`CallMediaSession.onCameraFailed`).
    func turnCamera(_ isOn: Bool, in run: CallRun) {
        guard run === self.run, !run.isFinished, center?.session?.camera.isOn != isOn else { return }
        changeCamera(in: run) { $0.isOn = isOn }
        // A camera that turns on answers a notice that it couldn't.
        if isOn, center?.session?.cameraNotice?.passes == false {
            showCameraNotice(nil, in: run)
        }
        // A video call is held away from the ear.
        if isOn, CallAudio.currentRoute() == .receiver {
            CallAudio.useSpeaker(true)
            refreshAudioRoute()
        }
        reportCapabilities(of: run)
        updateCameraOffSuggestion(in: run)
        noteSleepCamera(in: run)
        followQuiet(in: run)
    }

    /// From the camera that runs (`CallCameraChoice.flip`). A flip that lands on one camera where it would bring
    /// both says why.
    func flipCamera() {
        guard let run, !run.isFinished, let session = center?.session else { return }
        let block = session.localCameras.plan.bothBlock
        changeCamera(in: run) { $0.flip(block) }
        if block == .heat, center?.session?.camera.mode == .single(.back) {
            showOneCameraNotice(in: run)
        }
        updateCameraOffSuggestion(in: run)
    }

    /// Turns the front camera off while showing the back camera, or back on alongside it
    /// (`CallCameraChoice.toggleFrontCamera`). Says why when heat or Low Power Mode blocks both.
    func toggleFrontCamera() {
        guard let run, !run.isFinished, let session = center?.session else { return }
        let block = session.localCameras.plan.bothBlock
        let wasBackOnly = session.camera.mode == .single(.back)
        changeCamera(in: run) { $0.toggleFrontCamera(block) }
        if wasBackOnly, block == .heat, center?.session?.camera.mode == .single(.back) {
            showOneCameraNotice(in: run)
        }
        updateCameraOffSuggestion(in: run)
    }

    /// Critical heat or Low Power Mode narrowed this person's choice of both cameras to the one that runs
    /// (`CallCameraChoice.narrow`), and the call says why while the camera is on.
    func bothCamerasNarrowed(by block: CallBothCamerasBlock, in run: CallRun) {
        guard run === self.run, !run.isFinished else { return }
        var narrowed = false
        changeCamera(in: run) { narrowed = $0.narrow(for: block) }
        if narrowed, block == .heat, center?.session?.camera.isOn == true {
            showOneCameraNotice(in: run)
        }
        updateCameraOffSuggestion(in: run)
    }

    private func showOneCameraNotice(in run: CallRun) {
        let power = run.power?.state
        let isHot = power.map { $0.thermalState == .critical } ?? false
        showCameraNotice(.oneCamera(isLowPowerMode: power?.isLowPowerMode == true && !isHot), in: run)
    }

    /// The partner started sending both cameras after this phone, so only theirs runs and this phone keeps the
    /// camera that runs as main, alone, as a screen share that was taken over stops.
    /// The stage keeps drawing the pair until the partner's `camera` message, so both slide in one motion.
    func bothCamerasTaken(in run: CallRun) {
        guard run === self.run, !run.isFinished, let center else { return }
        let cameras = center.session?.localCameras
        changeCamera(in: run) { $0.giveUpBoth() }
        updateCameraOffSuggestion(in: run)
        if let cameras, cameras.staged.sendsBoth {
            center.session?.ownPairGivingWay = cameras
            Task { [weak self] in
                try? await Task.sleep(for: Self.ownPairWait)
                guard let self, self.run === run, self.center?.session?.ownPairGivingWay == cameras else { return }
                self.center?.session?.ownPairGivingWay = nil
                self.updatePictureInPicture()
            }
        }
    }

    /// Picture in Picture shows the partner's cameras in the strip too (`CallSession.crop(of:)`), and their
    /// whole frames keep their size, so no new frame size redraws it.
    func setScreenShapes(_ shapes: CallScreenShapes) {
        screenShapes = shapes
        center?.session?.stripShape = shapes.strip
        run?.media?.setScreenShapes(shapes)
        updatePictureInPicture()
    }

    func setPartnerFraming(_ framing: CallCameraFraming?, from surface: CallVideoSurface, in callID: UUID) {
        guard center?.session?.id == callID, framingBySurface[surface] != framing else { return }
        framingBySurface[surface] = framing
        run?.media?.setFramingForPartner(framingForPartner)
    }

    var framingForPartner: CallCameraFraming? {
        CallVideoSurface.allCases.lazy.compactMap { self.framingBySurface[$0] }.first
    }

    func watchFraming(of media: CallMediaSession, in run: CallRun) {
        media.onFraming = { [weak self, weak run] framing in
            guard let self, let run, run === self.run,
                  center?.session?.viewfinderFraming != framing
            else { return }
            center?.session?.viewfinderFraming = framing
        }
    }

    func swapCameras() {
        guard let run, !run.isFinished else { return }
        changeCamera(in: run) { $0.swapMain() }
    }

    private func changeCamera(in run: CallRun, _ change: (inout CallCameraChoice) -> Void) {
        guard let center, var session = center.session else { return }
        session.ownPairGivingWay = nil
        change(&session.camera)
        center.session = session
        run.media?.setCamera(session.camera)
    }

    func setBackCameraZoom(_ factor: Double) {
        if let applied = run?.media?.setBackCameraZoom(factor) {
            center?.backCamera?.zoom?.factor = applied
        }
    }

    func focusCamera(at point: CGPoint, in size: CGSize) -> Bool {
        guard let framePoint = localCameraFeeds.main.framePoint(at: point, in: size) else { return false }
        return run?.media?.focusCamera(at: framePoint) ?? false
    }

    func setBackCameraTorch(_ isOn: Bool) {
        run?.media?.setBackCameraTorch(isOn)
    }

    func partnerVoice() -> CallVoiceSample? {
        run?.media?.partnerVoice()
    }

    func readPartnerVoice() async -> CallVoiceSample? {
        guard let media = run?.media else { return nil }
        return await media.readPartnerVoice()
    }

    /// Returns the partner's time zone at once when already known (including a resolved `nil` when
    /// the partner does not share their location), avoiding a 1.5 s wait on every outgoing call.
    func partnerTimeZone() async -> TimeZone? {
        if hasLoadedPartnerTimeZone {
            return center?.partnerTimeZone
        }
        refreshCallContext()
        guard let refresh = partnerTimeZoneRefresh else {
            return center?.partnerTimeZone
        }
        await Self.wait(for: refresh, atMost: .milliseconds(1_500))
        return center?.partnerTimeZone
    }

    /// A task group can't do this: it waits for all its children, and waiting for another task's
    /// value doesn't stop on cancellation. `task` keeps running after the wait.
    static func wait(for task: Task<Void, Never>, atMost limit: Duration) async {
        let (ending, continuation) = AsyncStream.makeStream(of: Void.self)
        Task {
            await task.value
            continuation.finish()
        }
        let timeout = Task {
            try? await Task.sleep(for: limit)
            continuation.finish()
        }
        for await _ in ending {}
        timeout.cancel()
    }

    /// Reads the context now, so a screen shows what is known at once, then follows the server
    /// until the screen's task is cancelled. The partner's zone goes away when they stop sharing.
    func followCallContext() async {
        refreshCallContext()
        for await zoneID in backend.partnerTimeZoneUpdates() {
            center?.partnerTimeZone = zoneID.flatMap(TimeZone.init(identifier:))
            hasLoadedPartnerTimeZone = true
        }
    }

    /// Reads the partner and their time zone again in the background, so a call can start and
    /// ring without waiting for them.
    func refreshCallContext() {
        Task { _ = await CallPartner.current() }
        guard partnerTimeZoneRefresh == nil else { return }
        partnerTimeZoneRefresh = Task {
            defer { partnerTimeZoneRefresh = nil }
            do {
                let zone = try await backend.partnerTimeZoneID().flatMap(TimeZone.init(identifier:))
                center?.partnerTimeZone = zone
                hasLoadedPartnerTimeZone = true
            } catch {
                // Keep the last zone the server sent.
            }
        }
    }

    func makeVideoView(_ source: CallVideoSource) -> UIView {
        switch source {
        case .local:
            return localCameraFeeds.makeView()
        case .partner:
            let view = partnerCameraFeeds.makeView()
            pictureInPicture.track(view)
            return view
        case .partnerScreen:
            let view = partnerScreen.makeView()
            pictureInPicture.track(view)
            return view
        }
    }

    func makeVideoView(_ video: CallStageVideo) -> UIView {
        switch video {
        case let .local(lane):
            return localCameraFeeds.lanes[lane].makeView()
        case let .partner(lane):
            let view = partnerCameraFeeds.lanes[lane].makeView()
            pictureInPicture.track(view, lane: lane)
            return view
        case .partnerScreen:
            return makeVideoView(CallVideoSource.partnerScreen)
        }
    }

    func makeBackdropView(_ video: CallStageVideo) -> UIView {
        switch video {
        case let .local(lane): localCameraFeeds.lanes[lane].makeView()
        case let .partner(lane): partnerCameraFeeds.lanes[lane].makeView()
        case .partnerScreen: partnerScreen.makeView()
        }
    }

    func makePictureInPictureAnchor(partnerPhoto: UUID?, partnerName: String) -> UIView {
        let anchor = CallPictureInPictureAnchor()
        pictureInPicture.trackPhoto(anchor, assetID: partnerPhoto, name: partnerName)
        return anchor
    }

    func setPictureInPicturePresence(_ presence: CallPictureInPicturePresence) {
        pictureInPicture.setPresence(presence)
    }

    func setCamerasShown(_ shown: CallCamerasShown) {
        camerasShown = shown
        updateLocalFrameSync()
        run?.media?.setCamerasShown(shown)
    }

    /// Syncs local camera rendering to the partner's frames (or to the local main camera when the partner
    /// sends no video) so dual cameras don't wake the compositor out of phase 60-90 times a second.
    /// - Small previews always follow the lead feed.
    /// - In dual camera, the small inset always follows the lead feed; the big main camera also follows the
    ///   partner's frames once the phone reaches `CallHeat.fair` or warmer.
    func updateLocalFrameSync() {
        let session = center?.session
        let hasPartnerVideo = session?.isPartnerCameraOn == true || session?.isPartnerSharingScreen == true
        let sendsBoth = session?.localCameras.sending.sendsBoth == true
        let mainLane = session?.localCameras.sending.main ?? .first
        let heat = run?.power?.state.heat ?? .normal
        for lane in CallCameraLane.allCases {
            localCameraFeeds.lanes[lane].followers = []
        }
        if sendsBoth, !hasPartnerVideo {
            localCameraFeeds.lanes[mainLane].followers = [localCameraFeeds.lanes[mainLane.other]]
        }
        for lane in CallCameraLane.allCases {
            let waits: Bool = if camerasShown.own == .small {
                true
            } else if sendsBoth {
                lane != mainLane || (hasPartnerVideo && heat >= .fair)
            } else {
                false
            }
            localCameraFeeds.lanes[lane].waitsForLead = waits
        }
    }

    /// Asks the system to do something to the call, so its call UI stays in step. The system
    /// hands the request back to `handle(_:)`. `ifRefused` runs when the system has no such call.
    private func requestSystem(
        _ request: @escaping (any CallSystem) async throws -> Void,
        ifRefused: @escaping () -> Void
    ) {
        Task {
            do {
                try await request(system)
            } catch {
                ifRefused()
            }
        }
    }

    /// The partner's phone says when they mute, so the call shows it beside them.
    func watchPartnerMute(of media: CallMediaSession, in run: CallRun) {
        media.onPartnerMuted = { [weak self, weak run] isMuted in
            guard let self, let run, run === self.run, center?.session?.isPartnerMuted != isMuted else { return }
            center?.session?.isPartnerMuted = isMuted
            followQuiet(in: run)
            updatePictureInPicture()
        }
    }

    func applyMute(_ isMuted: Bool, in run: CallRun) {
        guard run === self.run else { return }
        run.media?.setMuted(isMuted)
        center?.session?.isMuted = isMuted
        followQuiet(in: run)
    }

    func observeProximity() -> any NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: UIDevice.proximityStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isIdle else { return }
                CallAudio.followProximity(isNearEar: UIDevice.current.proximityState)
                self.refreshAudioRoute()
            }
        }
    }

    func refreshAudioRoute() {
        guard !isIdle, let center else { return }
        CallAudio.logState("route refresh")
        CallAudio.verifyRunning(after: "route change")
        let route = CallAudio.currentRoute()
        sounds.setOnEarpiece(route == .receiver)
        if center.session?.audioRoute != route {
            center.session?.audioRoute = route
            noteSleepDisturbed("the sound moved to another route")
        }
    }

    /// The partner's `camera` message. The stage slides to it at once, and a lane that starts covers its
    /// picture until its first frame (`CallSession.hearPartnerCameras`).
    func partnerCamerasChanged(_ sending: CallCameraSending, in run: CallRun) {
        guard run === self.run, let center, let before = center.session?.partnerPictures,
              center.session?.partnerCameras != sending
        else { return }
        CallCameraTrace.shared.watch("the partner's camera message: \(sending.states), main \(sending.main)")
        center.session?.hearPartnerCameras(sending)
        for lane in CallCameraLane.allCases {
            if center.session?.partnerPictures[lane].isStarting == true, !before[lane].isStarting {
                partnerCameraFeeds.lanes[lane].newRun()
            }
            // A paused camera shows its own symbol instead of a blur, and a starting one its cover.
            partnerCameraFeeds.lanes[lane].watchForStalls(sending.states[lane] == .on)
        }
        // A lane that sends no frames, such as a paused one, has none to wait for.
        if sending.states[sending.main] == .on || sending.states[sending.main] == .starting {
            // The lane on screen keeps its last frame until the new main lane's first one replaces it.
            forgetPartnerLanesOff(except: partnerCameraFeeds.mainLane)
            partnerCameraFeeds.setMainLaneAtItsNextFrame(sending.main) { [weak self] in
                self?.forgetPartnerLanesOff(except: nil)
                self?.partnerMainLaneShown(in: run)
            }
        } else {
            forgetPartnerLanesOff(except: nil)
            partnerCameraFeeds.setMainLane(sending.main)
            partnerMainLaneShown(in: run)
        }
        updatePictureInPicture()
        updateLocalFrameSync()
        reportCapabilities(of: run)
        noteSleepCamera(in: run)
        followQuiet(in: run)
    }

    /// Empties the lanes that send nothing, so a camera that starts again later does not first show a
    /// picture or take a shape from before. A lane that stops keeps its last frame until the stage has slid its picture
    /// away or faded it (`PaeoniaMotion.callSlideDuration`), so it never shows as a black tile.
    private func forgetPartnerLanesOff(except shown: CallCameraLane?) {
        Task { [weak self] in
            try? await Task.sleep(for: PaeoniaMotion.callSlideDuration)
            guard let self, let states = center?.session?.partnerCameras.states else { return }
            for lane in CallCameraLane.allCases where lane != shown && states[lane] == .off {
                partnerCameraFeeds.lanes[lane].forgetLatestFrame()
                center?.session?.partnerPictures[lane].aspectRatio = nil
            }
        }
    }

    private func partnerMainLaneShown(in run: CallRun) {
        let lane = partnerCameraFeeds.mainLane
        guard run === self.run, let center, center.session?.partnerMainLane != lane else { return }
        center.session?.partnerMainLane = lane
        updatePictureInPicture()
        noteSleepCamera(in: run)
    }

    func localCamerasChanged(_ cameras: CallLocalCameras, in run: CallRun) {
        guard run === self.run, let center, center.session?.localCameras != cameras else { return }
        CallCameraTrace.shared.mark("this phone's cameras changed on screen")
        center.session?.localCameras = cameras
        localCameraFeeds.setMainLane(cameras.sending.main)
        updateLocalFrameSync()
        updateCameraOffSuggestion(in: run)
        // The partner's lone camera takes the strip beside this person's pair.
        updatePictureInPicture()
    }

    func partnerRunFrameShown(on lane: CallCameraLane) {
        guard let session = center?.session else { return }
        if session.partnerPictures[lane].isStarting {
            CallCameraTrace.note("the partner's \(lane) lane showed its first frame")
        }
        center?.session?.partnerFrameShown(on: lane)
        if session.partnerPictures[lane].isStarting { updatePictureInPicture() }
    }

    /// A lane of the partner's frames changed size, such as when they turn their phone. A new
    /// resolution in the same shape changes nothing on screen.
    func partnerVideoSizeChanged(_ size: CGSize, on lane: CallCameraLane) {
        CallCameraTrace.shared.mark("the partner's \(lane) lane showed \(Int(size.width))x\(Int(size.height))")
        guard let ratio = Self.aspectRatio(size, unlike: center?.session?.partnerPictures[lane].aspectRatio) else {
            return
        }
        center?.session?.partnerPictures[lane].aspectRatio = ratio
        updatePictureInPicture()
    }

    /// A lane of this phone's camera frames changed shape, such as when the person turns the phone.
    func localVideoSizeChanged(_ size: CGSize, on lane: CallCameraLane) {
        guard let ratio = Self.aspectRatio(size, unlike: center?.session?.localAspectRatios[lane]) else {
            return
        }
        center?.session?.localAspectRatios[lane] = ratio
    }

    /// The width of `size` over its height, or nil when it has none or `current` is about it.
    private static func aspectRatio(_ size: CGSize, unlike current: CGFloat?) -> CGFloat? {
        guard size.width > 0, size.height > 0 else { return nil }
        let ratio = size.width / size.height
        if let current, abs(current - ratio) < 0.01 { return nil }
        return ratio
    }

    func makePictureInPicture() -> CallPictureInPicture {
        CallPictureInPicture(
            partner: partnerCameraFeeds, partnerScreen: partnerScreen,
            framingChanged: { [weak self] framing in
                guard let self, let callID = center?.session?.id else { return }
                setPartnerFraming(framing, from: .pictureInPicture, in: callID)
            },
            restored: { [weak self] in self?.center?.returnedFromPictureInPicture?($0) })
    }

    func updatePictureInPicture() {
        guard let session = center?.session else {
            pictureInPicture.setEnabled(false)
            return
        }
        var shownCameras = session
        shownCameras.partnerCameras = session.partnerCamerasShowingFrames
        // From the ring of an outgoing call, so a caller who leaves during the ringback keeps the window,
        // and their camera with it, when the partner answers. An incoming ring shows on the system's UI.
        let (isOn, status): (Bool, LocalizedStringResource?) = switch session.phase {
        case .ringing: (session.direction == .outgoing, .callsStatusCalling)
        case .connecting: (true, .callsStatusConnecting)
        case .reconnecting: (true, .callsStatusReconnecting)
        case .active: (true, nil)
        case .ended: (false, nil)
        }
        // The partner's shared screen is what a person wants to keep watching in another app. With
        // no video from the partner, their photo shows where they are in the app, keeps this
        // phone's camera running outside the app, and turns into their video when they turn their
        // camera on. A camera paused before its first frame has nothing to show, so the photo
        // shows instead.
        let content: CallPictureInPicture.Content = if session.isPartnerSharingScreen {
            .screen
        } else if session.partnerMainCamera == .on
            || (session.partnerMainCamera == .paused && partnerCameraFeeds.main.hasFrame) {
            .camera(of: shownCameras)
        } else {
            .photo
        }
        pictureInPicture.show(content, showsCameraOff: session.isVideo || session.camera.isOn)
        pictureInPicture.setCameraPaused(session.partnerMainCamera == .paused)
        pictureInPicture.setCall(
            status: status.map { String(localized: $0) }, isPartnerMuted: session.isPartnerMuted,
            isSleeping: session.sleep.isAsleepHere)
        pictureInPicture.setEnabled(isOn)
    }
}
