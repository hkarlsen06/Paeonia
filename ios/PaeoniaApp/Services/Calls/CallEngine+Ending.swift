import Foundation

/// How a call leaves: its run and its audio as soon as it ends, and its ended screen after that.
extension CallEngine {
    /// Shows why a call could not start, such as a call back to someone who is no longer the
    /// partner, then clears it like an ended call.
    func showEnded(_ reason: CallEndReason) {
        guard isIdle else { return }
        if run != nil {
            removeRun()
            restoreAppAudio()
        }
        let session = CallSession(id: UUID(), direction: .outgoing, phase: .ended(reason))
        center?.session = session
        let linger = session.holdsEndedScreen ? Self.noAnswerLinger : Self.endedLinger
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: linger)
            guard !Task.isCancelled, let self, run == nil else { return }
            center?.session = nil
        }
    }

    /// Clears an ended call's screen now, as when the person swipes the no-answer screen down.
    func dismissEnded() {
        guard isIdle, center?.session?.isEnded == true else { return }
        clearTask?.cancel()
        clearTask = nil
        center?.session = nil
    }

    /// Ends the running call this person left without rejoining it. The server ends it only for the
    /// device it still has in the call, which is this one while the rejoin pill shows.
    func endCallToRejoin() {
        guard isIdle, let call = latestLiveCall, call.state == .active else { return }
        finishedCallIDs.insert(call.callID)
        offerRejoin(call)
        let (backend, deviceID) = (backend, deviceID)
        Task { try? await backend.endCall(callID: call.callID, deviceID: deviceID) }
    }

    /// Keeps an ended call's screen until `dismissEnded()`, while the person records or sends
    /// from it.
    func holdEnded() {
        guard isIdle, center?.session?.isEnded == true else { return }
        clearTask?.cancel()
        clearTask = nil
    }

    /// True once the ended call `callID` holds no audio any more: its run is gone, `CallAudio`
    /// has finished its work, and the system has deactivated the call's audio, or never
    /// activated it, as for an outgoing call that ended early. A recorder may start only then,
    /// because audio that starts before the system lets go is torn down. False when the system
    /// has not let go within `audioReleaseLimit`, and at once when a newer call holds the audio.
    func releaseAudio(of callID: UUID) async -> Bool {
        let deadline = ContinuousClock.now + Self.audioReleaseLimit
        while true {
            if let run {
                guard run.callID == callID, run.isFinished else { return false }
            } else if await !CallAudio.systemHoldsAudio() {
                // A call may have begun while `CallAudio` answered.
                guard run == nil else { return false }
                if PaeoniaAudioSession.isCallActive {
                    restoreAppAudio()
                }
                await CallAudio.drain()
                return run == nil
            }
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// An ended call lets go of its run and its audio as soon as its ended sound has played, and
    /// only its screen stays: for `endedLinger`, or for `noAnswerLinger` when it offers what to
    /// do next or says something to read (`CallSession.holdsEndedScreen`). The recorders on that
    /// screen wait for `releaseAudio(of:)`.
    func scheduleClear(of run: CallRun) {
        // In a task of its own, so the step of the state machine that ended the call finishes first.
        Task { [weak self] in
            await run.goodbye?.value
            self?.release(run)
        }
        let callID = run.callID
        let linger = center?.session?.holdsEndedScreen == true ? Self.noAnswerLinger : Self.endedLinger
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: linger)
            guard !Task.isCancelled, let self, isIdle, center?.session?.id == callID else { return }
            center?.session = nil
        }
    }

    /// Drops the finished call `run` and gives its audio back, unless a newer call has begun.
    private func release(_ run: CallRun) {
        guard self.run === run else { return }
        let clear = clearTask
        clearTask = nil
        removeRun()
        clearTask = clear
        restoreAppAudioOnceReleased()
        offerRejoin(latestLiveCall)
    }

    /// Waits for the system to deactivate the ended call's audio before the session goes back to
    /// the app, and for `endedLinger` at most, which is when it went back before the run and the
    /// ended screen were split.
    private func restoreAppAudioOnceReleased() {
        audioRestore?.cancel()
        audioRestore = Task { [weak self] in
            let deadline = ContinuousClock.now + Self.endedLinger
            while await CallAudio.systemHoldsAudio(), ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled, let self, run == nil else { return }
            restoreAppAudio()
        }
    }

    /// Gives the audio session back to the rest of the app once no call needs it.
    func restoreAppAudio() {
        audioRestore?.cancel()
        audioRestore = nil
        PaeoniaAudioSession.setCallActive(false)
        // Off the main thread, because setting the category can block for a moment, and after
        // the engine has stopped.
        CallAudio.queue.async { PaeoniaAudioSession.useAmbient() }
    }

    /// Drops the finished call and its video. The caller decides what happens to the audio
    /// session: a new call keeps it, and anything else restores it with `restoreAppAudio()`.
    func removeRun() {
        clearTask?.cancel()
        clearTask = nil
        run?.stop()
        run = nil
        framingBySurface.removeAll()
        center?.backCamera = nil
        sounds.stopAll()
        CallAudio.stopEngine()
        CallCameraTrace.shared.stop()
        partnerCameraFeeds.clear()
        localCameraFeeds.clear()
        partnerScreen.clear()
        CallSoundHistory.shared.clear()
    }
}
