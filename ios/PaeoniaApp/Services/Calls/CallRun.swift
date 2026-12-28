import Foundation
@preconcurrency import LiveCommunicationKit

/// One call's state machine and the work that runs for it.
final class CallRun {
    var machine: CallMachine
    /// Whether the start request that began this outgoing call still stands. Checked once more
    /// right before the server rings the partner. Always true for a tap in the app.
    var isStillWanted: @MainActor () -> Bool = { true }
    /// The couple an outgoing call is for, when it came from a shortcut, an alert or Recents. This phone can
    /// still show a former partner, so the server has to name the same couple before anyone's phone rings.
    var coupleID: UUID?
    /// The id the system call UI knows. It stays put if the server's call id changes.
    let conversationID: UUID
    /// Who rang this phone. Nil for a call that this person started.
    let callerUserID: UUID?
    /// Reports this incoming call to the system. A push for the same call waits for it
    /// (`CallEngine.reportIncoming`).
    var systemReport: Task<Void, Never>?
    var media: CallMediaSession?
    /// Starts `media` while it fetches the network servers. Nil once `media` exists or the start failed.
    var mediaStart: Task<Void, Never>?
    /// What this phone measured about the connection, for the report sent when the call ends.
    var quality = CallQualityTally()
    /// The phone's heat and battery while the call runs.
    var power: CallDevicePower?
    /// Clears `CallSession.shareNotice` once the call has shown it for a moment.
    var shareNotice: Task<Void, Never>?
    /// Clears `CallSession.photoNotice` once the call has shown it for a moment.
    var photoNotice: Task<Void, Never>?
    /// Clears a `CallSession.cameraNotice` that passes once the call has shown it for a moment.
    var cameraNotice: Task<Void, Never>?
    /// The hearts this phone sent and played in the last second (`CallHeartRate`).
    var sentHearts = CallHeartRate()
    var playedHearts = CallHeartRate()
    /// The last thing to do together this phone told the partner about, and the last the partner
    /// told it about, so neither is said twice in a row and opening the partner's callout says nothing back.
    var sentTogether: CallTogether?
    var receivedTogether: CallTogether?
    /// Numbers the live round's moves, so the two phones agree on one question (`CallRoundTurns`).
    var roundTurns = CallRoundTurns()
    /// What this phone hears of its own microphone while sleep mode is on (`CallEngine+Sleep.swift`).
    var sleepListening = CallSleepListening()
    /// Clears `CallSession.sleepNotice` once the call has shown it for a moment.
    var sleepNotice: Task<Void, Never>?
    /// Offers the quiet screen once both have been muted for a while.
    var quietOffer: Task<Void, Never>?
    /// Reasons the person waved away, so they stay away for the rest of the call.
    var dismissedCameraOffSuggestions: Set<CallCameraOffSuggestion> = []
    /// System camera effects (Portrait, Center Stage or Studio Light) are currently active on a running camera.
    var hasHeatAddingEffects = false
    var timers: [CallTimer: Task<Void, Never>] = [:]
    var heartbeat: Task<Void, Never>?
    /// Reads the server's row while the call rings, connects or reconnects (`CallEngine.updateRingWatch`).
    var ringWatch: Task<Void, Never>?
    /// Follows whether this person pauses their location (`CallEngine.followOwnPause`).
    var pauseWatch: Task<Void, Never>?
    /// Looks again when the pause runs out, or sooner when no relay answered.
    var pauseLook: Task<Void, Never>?
    /// Set while the person is paused and no relay answers.
    var relayTry: CallRelayTry?
    /// The call has said that it can still show this person's address, once for each pause.
    var saidAddressShows = false
    /// Tells the server the call ended here.
    var serverEnd: Task<Void, Never>?
    /// The person answered with "Answer with video", so their camera turns on once the server took
    /// the answer. Every other answer keeps it off.
    var answersWithVideo = false
    /// The end came from the system call UI, which already shows it.
    var isEndingFromSystem = false
    /// The person ended or declined with a button in the app. Every end reaches the engine through
    /// the system, so this tells an in-app decline from one on the Lock Screen or the call banner.
    var isEndingInApp = false
    /// Waits while the ended sound plays, before the system hears the call ended.
    var goodbye: Task<Void, Never>?

    init(machine: CallMachine, conversationID: UUID, callerUserID: UUID? = nil) {
        self.machine = machine
        self.conversationID = conversationID
        self.callerUserID = callerUserID
    }

    var callID: UUID {
        machine.callID
    }

    /// The caller's phone sends the offers.
    var role: CallMediaSession.Role {
        machine.isCaller ? .offerer : .answerer
    }

    var isFinished: Bool {
        if case .ended = machine.phase {
            return true
        }
        return false
    }

    func stop() {
        for timer in timers.values {
            timer.cancel()
        }
        timers = [:]
        heartbeat?.cancel()
        heartbeat = nil
        ringWatch?.cancel()
        ringWatch = nil
        mediaStart?.cancel()
        mediaStart = nil
        pauseWatch?.cancel()
        pauseWatch = nil
        pauseLook?.cancel()
        pauseLook = nil
        media?.close()
        media = nil
        if let power {
            power.stop()
            // Only a run that still watched the power ends the call's battery reports, so stopping
            // an old run again cannot end those of the call that replaced it.
            MemberStatusReporter.shared.follow(closely: false, because: .call)
        }
        power = nil
        goodbye?.cancel()
        shareNotice?.cancel()
        shareNotice = nil
        photoNotice?.cancel()
        photoNotice = nil
        cameraNotice?.cancel()
        cameraNotice = nil
        sleepNotice?.cancel()
        sleepNotice = nil
        quietOffer?.cancel()
        quietOffer = nil
    }
}
