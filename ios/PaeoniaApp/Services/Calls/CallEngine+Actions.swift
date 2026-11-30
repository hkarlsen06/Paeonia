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
            guard run === self.run, !run.isFinished, let center, center.session?.isCameraOn != isOn else { return }
            center.session?.isCameraOn = isOn
            run.media?.setCamera(isOn: isOn, front: center.session?.isUsingFrontCamera ?? true)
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
        guard let run, !run.isFinished, let center, var session = center.session else { return }
        session.isUsingFrontCamera.toggle()
        center.session = session
        if session.isCameraOn {
            run.media?.setCamera(isOn: true, front: session.isUsingFrontCamera)
        }
    }

    func setBackCameraZoom(_ factor: Double) {
        if let applied = run?.media?.setBackCameraZoom(factor) {
            center?.backCamera?.zoom?.factor = applied
        }
    }

    func focusCamera(at point: CGPoint, in size: CGSize) -> Bool {
        guard let framePoint = localVideo.framePoint(at: point, in: size) else { return false }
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
            return localVideo.makeView()
        case .partner:
            let view = partnerVideo.makeView()
            pictureInPicture.track(view)
            return view
        case .partnerScreen:
            let view = partnerScreen.makeView()
            pictureInPicture.track(view)
            return view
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

    func setPartnerCameraShown(_ size: CallShownSize) {
        partnerCameraShown = size
        run?.media?.setPartnerCameraShown(size)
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

    func partnerCameraChanged(_ state: CallCameraState, in run: CallRun) {
        guard run === self.run, let center, center.session?.partnerCamera != state else { return }
        center.session?.partnerCamera = state
        // A paused camera shows its own symbol instead of a blur.
        partnerVideo.watchForStalls(state == .on)
        if state == .off {
            partnerVideo.forgetLatestFrame()
        }
        updatePictureInPicture()
        reportCapabilities(of: run)
        noteSleepCamera(in: run)
    }

    /// The partner's frames changed size, such as when they turn their phone. A new resolution in
    /// the same shape changes nothing on screen.
    func partnerVideoSizeChanged(_ size: CGSize) {
        pictureInPicture.setVideoSize(size, of: .partner)
        guard size.width > 0, size.height > 0, let center, center.session != nil else { return }
        let ratio = size.width / size.height
        if let current = center.session?.partnerVideoAspectRatio, abs(current - ratio) < 0.01 { return }
        center.session?.partnerVideoAspectRatio = ratio
    }

    /// This phone's camera frames changed shape, such as when the person turns the phone.
    func localVideoSizeChanged(_ size: CGSize) {
        guard size.width > 0, size.height > 0, let center, center.session != nil else { return }
        let ratio = size.width / size.height
        if let current = center.session?.localVideoAspectRatio, abs(current - ratio) < 0.01 { return }
        center.session?.localVideoAspectRatio = ratio
    }

    func updatePictureInPicture() {
        guard let session = center?.session else {
            pictureInPicture.setEnabled(false)
            return
        }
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
        } else if session.partnerCamera == .on || (session.partnerCamera == .paused && partnerVideo.hasFrame) {
            .camera
        } else {
            .photo
        }
        pictureInPicture.show(content, showsCameraOff: session.isVideo || session.isCameraOn)
        pictureInPicture.setCameraPaused(session.partnerCamera == .paused)
        pictureInPicture.setEnabled(isTalking)
    }
}
