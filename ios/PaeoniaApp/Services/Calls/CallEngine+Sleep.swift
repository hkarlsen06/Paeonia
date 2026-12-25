import Foundation

/// Sleep mode: the mode both phones share, this phone's own rest, and the log lines an overnight
/// check reads under the `CallStats` category. `docs/features/calling.md` has the decisions. Nothing
/// here ends a call. Only the timer does, through `CallMachine`.
extension CallEngine {
    /// How long the call says that the partner turned sleep mode on or off.
    static let sleepNoticeLinger: Duration = .seconds(6)

    /// Turns sleep mode on or off for both phones. On while the mode is already on, it puts only this
    /// phone back to sleep after `wakeUpHere()`.
    func setSleepMode(_ isOn: Bool) {
        guard let run, !run.isFinished, isTalking, var sleep = center?.session?.sleep else { return }
        if sleep.choose(isOn: isOn) {
            sleepModeChanged(to: sleep, in: run, byPartner: false)
        } else {
            center?.session?.sleep = sleep
            updatePictureInPicture()
        }
    }

    /// Shows the call again on this phone only. The partner may still be asleep, so their phone keeps
    /// sleep mode, and so does the call: its timer, its silent end and the cameras' limits.
    func wakeUpHere() {
        guard let run, !run.isFinished, var sleep = center?.session?.sleep, sleep.isOn else { return }
        sleep.wakeUpHere()
        center?.session?.sleep = sleep
        updatePictureInPicture()
        CallStatsLog.note("sleep: woke up on this phone, sleep mode stays on")
    }

    func setSleepTimer(_ timer: CallSleepTimer) {
        guard let run, !run.isFinished, var sleep = center?.session?.sleep, sleep.isOn else { return }
        sleep.set(isOn: true, endsAt: timer.length.map { Date.now + $0 })
        sleepModeChanged(to: sleep, in: run, byPartner: false)
    }

    func watchSleep(of media: CallMediaSession, in run: CallRun) {
        media.onPartnerSleep = { [weak self, weak run] mode in
            guard let self, let run else { return }
            partnerSleepHeard(mode, in: run)
        }
        media.onPartnerRest = { [weak self, weak run] rest, counter in
            guard let self, let run, run === self.run, var sleep = center?.session?.sleep,
                  sleep.receiveRest(rest, counter: counter)
            else { return }
            center?.session?.sleep = sleep
            CallStatsLog.note("sleep: the partner's phone says \(rest.rawValue)")
        }
        media.onPartnerAway = { [weak self, weak run] in
            guard let self, let run, run === self.run, var sleep = center?.session?.sleep, sleep.partnerWentAway()
            else { return }
            center?.session?.sleep = sleep
            CallStatsLog.note("sleep: the partner's phone went away, so its rest is unknown")
        }
    }

    func partnerSleepHeard(_ mode: CallSleepMode, in run: CallRun) {
        guard run === self.run, !run.isFinished, var sleep = center?.session?.sleep,
              sleep.receive(mode, isCaller: run.machine.isCaller)
        else { return }
        sleepModeChanged(to: sleep, in: run, byPartner: true)
    }

    /// Carries out a change to the mode, from this person or the partner: the session, the
    /// machine's timer and silence, this phone's share and its camera's limits, and the partner's
    /// phone, which hears the mode this phone now has.
    private func sleepModeChanged(to sleep: CallSleep, in run: CallRun, byPartner: Bool) {
        guard run === self.run, let center, let old = center.session?.sleep else { return }
        center.session?.sleep = sleep
        let turned = old.isOn != sleep.isOn
        if turned {
            run.sleepListening = CallSleepListening()
            showSleepNotice(byPartner ? (sleep.isOn ? .partnerTurnedOn : .partnerTurnedOff) : nil, in: run)
        } else if byPartner, sleep.isOn, old.endsAt != nil || sleep.endsAt != nil {
            showSleepNotice(sleep.endsAt.map { .partnerSetTimer(endsAt: $0) } ?? .partnerRemovedTimer, in: run)
        }
        send(.sleepChanged(isOn: sleep.isOn, endsAt: sleep.endsAt), to: run)
        if turned, sleep.isOn {
            // Nobody watches a shared screen in a sleeping call. A camera stays as its person left
            // it, and `setSleep` below lowers what it sends.
            run.media?.stopScreenShare(notice: .stoppedForSleep)
        }
        let timer = sleep.endsAt.map { "ends at \($0.formatted(.iso8601))" } ?? "no timer"
        CallStatsLog.note("""
            sleep mode \(sleep.isOn ? "on" : "off") version \(sleep.mode.version), \
            changed \(byPartner ? "by the partner" : "here"), \(timer), \(cameraLine()), \(powerLine(of: run))
            """)
        run.media?.setSleep(center.session?.sleep ?? sleep)
        updateRest(in: run)
        followQuiet(in: run)
    }

    private func showSleepNotice(_ notice: CallSleepNotice?, in run: CallRun) {
        run.sleepNotice?.cancel()
        run.sleepNotice = nil
        center?.session?.sleepNotice = notice
        guard notice != nil else { return }
        run.sleepNotice = Task { [weak self, weak run] in
            try? await Task.sleep(for: Self.sleepNoticeLinger)
            guard !Task.isCancelled, let self, let run, run === self.run else { return }
            center?.session?.sleepNotice = nil
        }
    }

    // MARK: This phone's rest

    /// One sample of the sent audio's level, about every 2 seconds while the phones are connected.
    func listenForRest(_ sample: CallStatsSample, in run: CallRun) {
        let previous = run.sleepListening.previous
        run.sleepListening.previous = sample
        guard run === self.run, !run.isFinished, let session = center?.session, session.sleep.isOn else { return }
        let level = session.isMuted ? nil : previous.flatMap { sample.microphoneLevel(since: $0) }
        if let level {
            run.sleepListening.quiet.note(level: level, at: .now)
        } else {
            run.sleepListening.quiet.noteUnknown()
        }
        if let line = run.sleepListening.minute.add(level, at: .now) {
            let quiet = run.sleepListening.quiet.quietSince.map { "\(Int(Date.now.timeIntervalSince($0) / 60)) min" }
                ?? "unknown"
            CallStatsLog.note("""
                sleep minute: \(line), quiet for \(quiet), rest \(session.sleep.rest.rawValue), \
                partner \(session.sleep.partnerRest.rawValue), muted \(session.isMuted), \
                \(cameraLine(sending: sample)), \(powerLine(of: run))
                """)
        }
        updateRest(in: run)
    }

    /// Something happened to this phone's audio that the level cannot be trusted across, such as an
    /// interruption, a new audio engine, another route or a dropped connection. The quiet time
    /// starts over. Outside sleep mode it does nothing.
    func noteSleepDisturbed(_ reason: String) {
        guard let run, !run.isFinished, center?.session?.sleep.isOn == true else { return }
        run.sleepListening.quiet.noteUnknown()
        CallStatsLog.note("sleep: \(reason), so the quiet time starts over")
        updateRest(in: run)
    }

    /// Works this phone's rest out again, and tells the partner's phone when it changed.
    func updateRest(in run: CallRun) {
        guard run === self.run, var sleep = center?.session?.sleep, sleep.isOn else { return }
        let rest = run.sleepListening.quiet.rest(isPluggedIn: run.power?.state.isPluggedIn ?? false, at: .now)
        guard sleep.setRest(rest) else { return }
        center?.session?.sleep = sleep
        run.media?.sendRest(sleep)
        CallStatsLog.note("sleep: this phone is \(rest.rawValue), \(powerLine(of: run))")
    }

    /// A camera turned on, off or paused on either phone. In sleep mode the overnight check reads
    /// it next to the phone's battery and heat. Outside sleep mode it logs nothing.
    func noteSleepCamera(in run: CallRun) {
        guard run === self.run, !run.isFinished, center?.session?.sleep.isOn == true else { return }
        CallStatsLog.note("sleep: \(cameraLine()), \(powerLine(of: run))")
    }

    /// The last line of a call that ended in sleep mode, for the overnight check.
    func noteSleepEnd(of run: CallRun, reason: CallEndReason, server: CallServerEnd?) {
        guard run.machine.isSleeping else { return }
        CallStatsLog.note("""
            sleep: the call ended (\(String(describing: reason))), \
            \(server == .endAsleep ? "marked as ended while asleep" : "not marked as asleep"), \(powerLine(of: run))
            """)
    }

    /// Both phones' cameras, lane by lane, and with `sample` the picture each of this phone's lanes sends
    /// now.
    private func cameraLine(sending sample: CallStatsSample? = nil) -> String {
        guard let session = center?.session else { return "camera unknown" }
        let own = session.localCameras.sending.states
        let sent = CallCameraLane.allCases.filter { own[$0] != .off }.map { lane in
            let picture = session.camera.isOn ? sample?.video[.camera(lane)].sentLine : nil
            return " \(lane.rawValue)\(picture ?? "")"
        }
        return "camera \(session.camera.isOn ? "on" : "off")\(sent.joined(separator: ",")), "
            + "partner's camera \(Self.laneStates(session.partnerCameras.states))"
    }

    private static func laneStates(_ states: CallByLane<CallCameraState>) -> String {
        let running = CallCameraLane.allCases.filter { states[$0] != .off }
        return running.isEmpty ? "off" : running.map { "\($0.rawValue) \(states[$0])" }.joined(separator: ", ")
    }

    private func powerLine(of run: CallRun) -> String {
        guard let power = run.power?.state else { return "power unknown" }
        let battery = power.batteryLevel.map { "\(Int(($0 * 100).rounded()))%" } ?? "unknown"
        return "plugged in \(power.isPluggedIn), battery \(battery), heat \(power.thermalState.rawValue)"
    }

    private var isTalking: Bool {
        switch center?.session?.phase {
        case .active, .reconnecting: true
        default: false
        }
    }
}

private nonisolated extension CallStatsSample.SentVideo {
    /// The picture the camera sends now, for the "sleep minute" line. Empty before its first frame.
    var sentLine: String {
        guard let frameWidth, let frameHeight else { return "" }
        return " sending \(frameWidth)x\(frameHeight) at \(framesPerSecond.map { Int($0.rounded()) } ?? 0) fps"
    }
}

/// What one phone hears of its own microphone while sleep mode is on.
nonisolated struct CallSleepListening: Sendable {
    var quiet = CallQuiet()
    /// The sample before, which the next one's level is measured from.
    var previous: CallStatsSample?
    var minute = CallLevelMinute()
}

/// The quietest and loudest level of a minute's samples, for one log line a minute. A night of
/// lines sets `CallQuiet.loudLevel`.
nonisolated struct CallLevelMinute: Sendable {
    static let length: TimeInterval = 60

    private var startedAt: Date?
    private var quietest: Double?
    private var loudest: Double?
    private var samples = 0
    private var withoutLevel = 0

    /// Adds a sample, nil when the phone could not measure. Returns the minute's line once the
    /// minute is full, and starts the next.
    mutating func add(_ level: Double?, at now: Date) -> String? {
        let start = startedAt ?? now
        startedAt = start
        samples += 1
        if let level {
            quietest = min(quietest ?? level, level)
            loudest = max(loudest ?? level, level)
        } else {
            withoutLevel += 1
        }
        guard now.timeIntervalSince(start) >= Self.length else { return nil }
        defer { self = CallLevelMinute() }
        guard let quietest, let loudest else { return "no level in \(samples) samples" }
        return """
            level \(Int(quietest.rounded())) to \(Int(loudest.rounded())) dBFS in \(samples) samples, \
            \(withoutLevel) without a level
            """
    }
}
