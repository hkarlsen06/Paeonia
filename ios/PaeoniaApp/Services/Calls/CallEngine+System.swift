import AVFoundation
import Foundation

/// The system's requests and audio, and what its call UI shows about the call.
extension CallEngine: CallSystemDelegate {
    func handle(_ request: CallSystemRequest) {
        switch request.action {
        case .start:
            handleStart(request)
        case let .startFromSystem(handle, isVideo):
            handleStartFromSystem(request, handle: handle, isVideo: isVideo)
        case .join:
            handleJoin(request)
        case .end:
            handleEnd(request)
        case let .mute(isMuted):
            handleMute(request, isMuted: isMuted)
        }
    }

    func handleTimeout(_ request: CallSystemRequest) {
        guard let run, request.conversationID == run.conversationID,
              request.action == .start || request.action == .join
        else {
            return
        }
        send(.failed(.other), to: run)
    }

    func audioActivated(_ audioSession: AVAudioSession) {
        // Runs on `CallAudio.queue` ahead of the activation, so the engine starts in the call's category.
        CallAudio.ensureCallCategory()
        CallAudio.didActivate(audioSession)
        CallAudio.logState("activated")
        if let run, !run.isFinished {
            run.quality.noteAudioActivated(at: .now)
            send(.audioActivated, to: run)
        }
        refreshAudioRoute()
    }

    func audioDeactivated(_ audioSession: AVAudioSession) {
        CallAudio.didDeactivate(audioSession)
        noteSleepDisturbed("the system deactivated the call's audio")
        if let run, !run.isFinished {
            send(.audioDeactivated, to: run)
        }
    }

    /// Follows audio interruptions (Siri, alarms, other apps) so a WebRTC audio engine that fails
    /// to resume recording when the interruption ends gets recovered. Sleep mode's quiet time starts
    /// over at each, and the log says 2 seconds after the audio may resume whether the microphone
    /// records again, which the alarm check in `docs/features/calling.md` ("Needs a phone") reads.
    func observeAudioInterruptions() -> [any NSObjectProtocol] {
        let inactive = NotificationCenter.default.addObserver(
            forName: AVAudioSession.didBecomeInactiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isIdle else { return }
                CallAudio.logState("session inactive")
                self.noteSleepDisturbed("the call's audio was interrupted")
            }
        }
        let resume = NotificationCenter.default.addObserver(
            forName: AVAudioSession.resumptionRecommendationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isIdle else { return }
                CallAudio.logState("resumption recommended")
                CallAudio.verifyRunning(after: "interruption")
                self.noteSleepDisturbed("the call's audio may resume after an interruption")
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, !self.isIdle else { return }
                    CallAudio.logState("2 s after resumption")
                }
            }
        }
        return [inactive, resume]
    }

    /// Follows restarts of the system's audio service, which iOS announces with
    /// `mediaServicesWereResetNotification`.
    func rebuildAudioAfterServiceRestarts() -> any NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.audioServiceRestarted() }
        }
    }

    /// Sets the call's audio up again (`CallAudio.rebuildAfterServiceRestart`). The call counts
    /// as without audio until the engine is back or the system activates the audio again, and
    /// fails when neither happens in time, instead of running without sound.
    func audioServiceRestarted() {
        CallAudio.logState("audio service restarted")
        noteSleepDisturbed("the audio service restarted")
        if let run, !run.isFinished {
            send(.audioLost, to: run)
        }
        CallAudio.rebuildAfterServiceRestart(
            sounds: sounds,
            isInCall: PaeoniaAudioSession.isCallActive
        ) { [weak self] in
            guard let self, let run, !run.isFinished else { return }
            CallAudio.logState("audio back after restart")
            send(.audioActivated, to: run)
            refreshAudioRoute()
        }
        refreshAudioRoute()
    }

    func systemReset() {
        if let run, !run.isFinished {
            run.isEndingFromSystem = true
            send(.failed(.other), to: run)
        }
    }

    /// The system keeps the call's audio until the request is fulfilled, so the ended sound
    /// plays first.
    private func handleEnd(_ request: CallSystemRequest) {
        guard let run, run.conversationID == request.conversationID, !run.isFinished else {
            return request.fulfill()
        }
        run.isEndingFromSystem = true
        guard run.machine.direction == .incoming, run.machine.phase == .ringing, !run.isEndingInApp else {
            send(.hangUp, to: run)
            afterGoodbye(in: run, request.fulfill)
            return
        }
        declineFromSystem(run, request)
    }

    /// The person declined on the Lock Screen or the call banner, where the system offers no reply.
    /// A quiet notification offers one. The decline may reach a phone that woke only for the
    /// call's push, so the work runs in a background task, and the notification is posted before
    /// the decline goes to the server.
    private func declineFromSystem(_ run: CallRun, _ request: CallSystemRequest) {
        let background = BackgroundTaskToken(name: "Decline call")
        let (callID, callerUserID) = (run.callID, run.callerUserID)
        Task {
            await CallDeclineReplyNotice.post(callID: callID, callerUserID: callerUserID)
            send(.hangUp, to: run)
            request.fulfill()
            await run.serverEnd?.value
            background.end()
        }
    }

    private func handleMute(_ request: CallSystemRequest, isMuted: Bool) {
        if let run, run.conversationID == request.conversationID {
            applyMute(isMuted, in: run)
        }
        request.fulfill()
    }

    func reportProgress(of run: CallRun, from previous: CallPhase) {
        guard run.machine.direction == .outgoing else { return }
        switch (previous, run.machine.phase) {
        case (.ringing, .connecting):
            system.reportConnecting(run.conversationID)
        case (.connecting, .active):
            system.reportConnected(run.conversationID, at: .now)
        case (.ringing, .active):
            system.reportConnecting(run.conversationID)
            system.reportConnected(run.conversationID, at: .now)
        case let (.ringing, .reconnecting(since)):
            // A call that rejoins a running one is under way from the start, and keeps its time.
            system.reportConnecting(run.conversationID)
            system.reportConnected(run.conversationID, at: since)
        default:
            break
        }
    }

    /// A call that started as video stays video for the system, so a moment with both cameras
    /// off does not turn it into an audio call there.
    func reportCapabilities(of run: CallRun) {
        guard let session = center?.session else { return }
        let hasVideo = session.isVideo || session.camera.isOn || session.isPartnerCameraOn
            || session.isSharingScreen || session.isPartnerSharingScreen
        system.reportUpdated(run.conversationID, hasVideo: hasVideo)
    }
}
