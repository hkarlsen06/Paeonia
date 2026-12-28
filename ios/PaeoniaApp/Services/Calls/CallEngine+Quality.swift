import Foundation

/// What this phone measures about a call's connection, and the report it sends when the call ends.
extension CallEngine {
    /// Logs how long the phones took to connect after the answer, once per call, under the
    /// `CallStats` category.
    func noteQuality(of run: CallRun, from previous: CallPhase) {
        let phase = run.machine.phase
        guard phase != previous else { return }
        let wasConnected = run.quality.answerToConnectedMilliseconds != nil
        run.quality.noteChange(from: previous, to: phase, at: .now)
        guard !wasConnected, let milliseconds = run.quality.answerToConnectedMilliseconds else { return }
        let side = run.machine.direction == .incoming ? "answered here" : "partner answered"
        CallStatsLog.note("connected \(milliseconds) ms after the answer (\(side))")
    }

    /// Feeds the run's tally what the media measures.
    func measureQuality(of media: CallMediaSession, in run: CallRun) {
        media.onStatsSample = { [weak self, weak run] sample in
            guard let run else { return }
            run.quality.add(sample, thermalState: ProcessInfo.processInfo.thermalState)
            self?.listenForRest(sample, in: run)
            // The direct path ended, and the relay carries the call.
            if sample.localCandidateType == "relay" { self?.forgetSilentRelay(in: run) }
        }
        media.onFirstSound = { [weak self, weak run] moment, instant in
            guard let self, let run else { return }
            noteSound(moment, at: instant, in: run)
        }
        media.onNetworkChange = { [weak self, weak run] in
            guard let run else { return }
            run.quality.noteNetworkChange()
            self?.followOwnPause(in: run)
        }
        media.onCameraEffects = { [weak self, weak run] effects in
            guard let run else { return }
            run.quality.noteCameraEffects(effects)
            run.hasHeatAddingEffects = effects.active.hasHeatAdding
            self?.updateCameraOffSuggestion(in: run)
        }
    }

    /// Logs the steps to the first sound once the partner's voice plays here.
    private func noteSound(_ moment: CallSoundMoment, at instant: ContinuousClock.Instant, in run: CallRun) {
        run.quality.noteSound(moment, at: instant)
        if moment == .played, let line = run.quality.firstSoundLine {
            CallStatsLog.note(line)
        }
    }

    /// Sends the report once, without holding up the end of the call. A failed send is dropped.
    /// The server never had a call that was not registered. A call answered on or moved to
    /// another device goes on there, which reports for this person, and a ring declined on
    /// another device connected nothing here.
    func sendQualityReport(of run: CallRun, reason: CallEndReason) {
        let endedOnAnotherDevice = reason == .answeredElsewhere || reason == .movedElsewhere
            || reason == .declinedElsewhere
        guard run.machine.isRegistered, !endedOnAnotherDevice else { return }
        run.quality.noteHeat(ProcessInfo.processInfo.thermalState)
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let report = run.quality.report(endReason: reason, appBuild: build, at: .now)
        let callID = run.callID
        Task { [backend] in
            try? await backend.reportQuality(callID: callID, report: report)
        }
    }
}
