import Foundation
import UIKit

/// What the call screens ask for, and the call state they show.
extension CallEngine: CallEngineActions {
    func startCall(video: Bool, requestedHandle: String?, isStillWanted: @escaping @MainActor () -> Bool) {
        Task { await startOutgoing(requestedHandle: requestedHandle, video: video, isStillWanted: isStillWanted) }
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
                guard await CallAudio.cameraAllowed() else { return }
            }
            guard run === self.run, !run.isFinished, center?.session?.camera.isOn != isOn else { return }
            changeCamera(in: run) { $0.isOn = isOn }
            // A video call is held away from the ear.
            if isOn, CallAudio.currentRoute() == .receiver {
                CallAudio.useSpeaker(true)
                refreshAudioRoute()
            }
            reportCapabilities(of: run)
            updateCameraOffSuggestion(in: run)
            noteSleepCamera(in: run)
        }
    }

    func flipCamera() {
        guard let run, !run.isFinished else { return }
        changeCamera(in: run) { $0.flip() }
    }

    /// The partner started sending both cameras after this phone, so only theirs runs and this phone goes
    /// back to its front camera, as a screen share that was taken over stops.
    /// The stage keeps drawing the pair until the partner's `camera` message, so both slide in one motion.
    func bothCamerasTaken(in run: CallRun) {
        guard run === self.run, !run.isFinished, let center else { return }
        let cameras = center.session?.localCameras
        changeCamera(in: run) { $0.giveUpBoth() }
        if let cameras, cameras.staged.sendsBoth {
            center.session?.ownPairGivingWay = cameras
            fillPartnersCutPictures()
            Task { [weak self] in
                try? await Task.sleep(for: Self.ownPairWait)
                guard let self, self.run === run, self.center?.session?.ownPairGivingWay == cameras else { return }
                self.center?.session?.ownPairGivingWay = nil
                fillPartnersCutPictures()
            }
        }
    }

    func setStripShape(_ ratio: CGFloat) {
        let shape = CallStripShape.sent(ratio)
        stripShape = shape
        center?.session?.stripShape = shape
        for lane in CallCameraLane.allCases {
            partnerCameraFeeds.lanes[lane].strip = shape
        }
        followPartnerCrops()
        run?.media?.setStripShape(shape)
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

    /// Returns the partner's time zone at once when already known and refreshes it
    /// in the background for the next call. Only a cold first call waits briefly.
    func partnerTimeZone() async -> TimeZone? {
        refreshCallContext()
        if let known = center?.partnerTimeZone {
            return known
        }
        let deadline = ContinuousClock.now + .milliseconds(1_500)
        // Waiting on the read's task cannot stop early, so check every 50 ms.
        while partnerTimeZoneRefresh != nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return center?.partnerTimeZone
    }

    func refreshCallContext() {
        Task { _ = await CallPartner.current() }
        guard partnerTimeZoneRefresh == nil else { return }
        partnerTimeZoneRefresh = Task {
            defer { partnerTimeZoneRefresh = nil }
            do {
                let zone = try await backend.partnerTimeZoneID().flatMap(TimeZone.init(identifier:))
                center?.partnerTimeZone = zone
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
        run?.media?.setCamerasShown(shown)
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

    func applyMute(_ isMuted: Bool, in run: CallRun) {
        guard run === self.run else { return }
        run.media?.setMuted(isMuted)
        center?.session?.isMuted = isMuted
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
        guard run === self.run, let center, let shown = center.session?.partnerCameras, shown != sending else { return }
        CallCameraTrace.shared.watch("the partner's camera message: \(sending.states), main \(sending.main)")
        center.session?.hearPartnerCameras(sending)
        fillPartnersCutPictures()
        for lane in CallCameraLane.allCases {
            if sending.states[lane] != .off, shown.states[lane] == .off { partnerCameraFeeds.lanes[lane].newRun() }
            // A paused camera shows its own symbol instead of a blur.
            partnerCameraFeeds.lanes[lane].watchForStalls(sending.states[lane] == .on)
        }
        followPartnerCrops()
        // A lane that sends no frames, such as a paused one, has none to wait for.
        if sending.states[sending.main] == .on {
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
        reportCapabilities(of: run)
        noteSleepCamera(in: run)
    }

    /// The partner's lanes take the crops of their `camera` message and this screen's strip, so a swap or a new
    /// strip eases the face into its new cut (`CallReframe`).
    private func followPartnerCrops() {
        guard let sending = center?.session?.partnerCameras else { return }
        let crops = sending.crops(strip: stripShape)
        for lane in CallCameraLane.allCases {
            partnerCameraFeeds.lanes[lane].setCrop(crops[lane])
        }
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
        if partnerCameraFeeds.main.frameSize != .zero {
            pictureInPicture.setVideoSize(partnerCameraFeeds.main.frameSize, of: .partner)
        }
        updatePictureInPicture()
        noteSleepCamera(in: run)
    }

    func localCamerasChanged(_ cameras: CallLocalCameras, in run: CallRun) {
        guard run === self.run, let center, center.session?.localCameras != cameras else { return }
        CallCameraTrace.shared.mark("this phone's cameras changed on screen")
        center.session?.localCameras = cameras
        let crops = cameras.crops
        for lane in CallCameraLane.allCases {
            localCameraFeeds.lanes[lane].setCrop(crops[lane])
        }
        localCameraFeeds.setMainLane(cameras.sending.main)
        fillPartnersCutPictures()
    }

    /// The partner cuts their lone camera only to the strip of this phone's pair, so while the stage draws no
    /// pair a cut picture of theirs is on its way back to uncut, and fills its tile (`CallSession.isUncutting`).
    private func fillPartnersCutPictures() {
        guard let session = center?.session else { return }
        let fills = !session.shownLocalCameras.sendsBoth && !session.partnerCameras.sendsBoth
        for lane in CallCameraLane.allCases {
            partnerCameraFeeds.lanes[lane].fillsCutPictures = fills
            partnerCameraFeeds.lanes[lane].isInStrip = session.laysOutInStrip(lane)
        }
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
        if lane == partnerCameraFeeds.mainLane {
            pictureInPicture.setVideoSize(size, of: .partner)
        }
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

    func updatePictureInPicture() {
        guard let session = center?.session else {
            pictureInPicture.setEnabled(false)
            return
        }
        var shownCameras = session
        shownCameras.partnerCameras = session.partnerCamerasShowingFrames
        let isTalking = switch session.phase {
        case .active, .reconnecting: true
        default: false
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
            .camera(
                shownCameras.arrangement(of: .partner),
                shapes: CallByLane { shownCameras.layoutAspectRatio(of: .partner($0), sideways: false) })
        } else {
            .photo
        }
        pictureInPicture.show(content, showsCameraOff: session.isVideo || session.camera.isOn)
        pictureInPicture.setCameraPaused(session.partnerMainCamera == .paused)
        pictureInPicture.setEnabled(isTalking)
    }
}
