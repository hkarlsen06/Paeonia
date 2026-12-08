import Foundation

/// How well the call runs: a weak connection, the partner's video standing still, and this
/// phone's heat and battery.
extension CallEngine {
    func dismissCameraOffSuggestion() {
        guard let run, let suggestion = center?.session?.cameraOffSuggestion else { return }
        run.dismissedCameraOffSuggestions.insert(suggestion)
        updateCameraOffSuggestion(in: run)
    }

    func watchConnection(of media: CallMediaSession, in run: CallRun) {
        media.onWeakConnection = { [weak self, weak run] side in
            guard let self, let run, run === self.run, let center, center.session?.weakConnection != side else {
                return
            }
            center.session?.weakConnection = side
        }
        media.onWeakUpload = { [weak self, weak run] isWeak in
            guard let self, let run, run === self.run, let center, center.session?.pausesVideoForWeakUpload != isWeak
            else { return }
            center.session?.pausesVideoForWeakUpload = isWeak
        }
    }

    func partnerVideoStallChanged(_ isStalled: Bool, on lane: CallCameraLane) {
        guard let center, center.session?.partnerPictures[lane].isStalled != isStalled else { return }
        center.session?.partnerPictures[lane].isStalled = isStalled
    }

    func watchPower(of run: CallRun) {
        let power = CallDevicePower { [weak self, weak run] state in
            guard let self, let run, run === self.run else { return }
            run.quality.notePower(state, at: .now)
            run.media?.setPower(heat: state.heat, isLowPowerMode: state.isLowPowerMode)
            applyThermalTuning(state.heat)
            updateCameraOffSuggestion(in: run)
            // Plugging in or unplugging changes whether this phone rests.
            updateRest(in: run)
        }
        run.power = power
        run.quality.notePower(power.state, at: .now)
        applyThermalTuning(power.state.heat)
        // The partner follows the battery closely for the length of the call. `CallRun.stop` ends it.
        MemberStatusReporter.shared.follow(closely: true, because: .call)
    }

    /// Tunes face-detection cadence, pre-shutter Live Photo buffering and dual-camera frame sync for `heat`.
    func applyThermalTuning(_ heat: CallHeat) {
        CallFaceCamera.shared.setHeat(heat)
        let recordsBeforeShutter = heat < .warm
        for lane in CallCameraLane.allCases {
            partnerCameraFeeds.lanes[lane].history?.setRecordsBeforeShutter(recordsBeforeShutter)
            localCameraFeeds.lanes[lane].history?.setRecordsBeforeShutter(recordsBeforeShutter)
        }
        partnerScreen.history?.setRecordsBeforeShutter(recordsBeforeShutter)
        updateLocalFrameSync()
    }

    func updateCameraOffSuggestion(in run: CallRun) {
        guard run === self.run, let center, let session = center.session, let power = run.power else { return }
        let isBothCamerasOn = session.camera.isOn && session.localCameras.plan.mode?.isBoth == true
        let suggestion = power.state.cameraOffSuggestion(
            isCameraOn: session.camera.isOn,
            isBothCamerasOn: isBothCamerasOn,
            hasHeatAddingEffects: run.hasHeatAddingEffects,
            dismissed: run.dismissedCameraOffSuggestions,
            batteryWasFine: power.batteryWasFine
        )
        if session.cameraOffSuggestion != suggestion {
            center.session?.cameraOffSuggestion = suggestion
        }
    }
}
