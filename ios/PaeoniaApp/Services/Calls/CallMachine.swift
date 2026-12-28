import Foundation

/// Something that happened to the call. `CallMachine.reduce` turns it into the next phase and the
/// work the engine does next.
nonisolated enum CallEvent: Equatable, Sendable {
    /// `start_call` returned. Its call is the couple's live call when there was one: the partner's
    /// ringing call, or a call that moved to this device.
    case registered(StartedCall)
    /// This phone answered the incoming call and the server accepted it, at this `devicesVersion`.
    case answered(devicesVersion: Int)
    /// What `calls:get_live_call` returned. Nil when the couple has no live call.
    case liveCall(LiveCall?)
    /// The phones reached each other, for the first time or again.
    case connected
    /// The connection between the phones dropped.
    case connectionLost
    /// The partner's app came back with a new connection, such as after iOS closed it.
    case partnerReturned
    /// The system activated the call's audio (`conversationManager(_:didActivate:)`).
    case audioActivated
    /// The system deactivated it (`conversationManager(_:didDeactivate:)`).
    case audioDeactivated
    /// The system's audio service restarted and took the call's audio with it. The audio is
    /// back at the next `audioActivated`.
    case audioLost
    /// The person ended or declined the call on this phone.
    case hangUp
    /// The call ended somewhere the server already knows about, such as an answer that came too late.
    case ended(CallEndReason)
    /// The server's answer to `askRingOutcome`, nil when the request failed. It counts only while
    /// the machine still waits for that same `ask`.
    case ringOutcome(CallBackend.RingOutcome?, ask: Int)
    /// Sleep mode turned on or off, or its timer changed (`CallSleep`). `endsAt` is when the call
    /// ends by itself, nil without a timer.
    case sleepChanged(isOn: Bool, endsAt: Date?)
    /// Something failed on this phone.
    case failed(CallFailure)
    /// `start_call` failed without an answer from the server, such as a timeout. The server may
    /// have started the call anyway.
    case startUnconfirmed(CallFailure)
    case timerFired(CallTimer)
}

nonisolated enum CallTimer: Hashable, Sendable {
    /// The ring ran out. A fallback for when `get_live_call` cannot say so.
    case ring
    /// The phones did not reach each other after the answer.
    case connect
    /// The connection did not come back.
    case reconnect
    /// The system did not activate the audio after an incoming call was answered or an
    /// outgoing one connected, or the audio did not come back after it was lost.
    case audioActivation
    /// The server did not say in time how an incoming ring ended.
    case ringOutcome
    /// Sleep mode's timer ran out, so the call ends.
    case sleep
}

/// What ending the call asks of the server.
nonisolated enum CallServerEnd: Equatable, Sendable {
    case decline
    /// Stops an incoming ring that this phone could not take, such as with the microphone refused,
    /// so the caller is not told nobody answered.
    case couldNotAnswer
    case end
    /// The call ended by itself in sleep mode, on its timer or after a drop, so its row in the
    /// chat says it ended while they slept (`end_call`'s `p_asleep`).
    case endAsleep
}

/// How a call the two of them talked on ended, for the ended sound and haptic.
nonisolated enum CallGoodbye: Equatable, Sendable {
    /// This person hung up.
    case hungUpHere
    /// The partner hung up, or the call dropped. The phone taps too, as an iPhone does.
    case endedThere
}

/// Work the engine does after a transition.
nonisolated enum CallEffect: Equatable, Sendable {
    case startTimer(CallTimer, fireAt: Date)
    case cancelTimer(CallTimer)
    /// Start the media session while the call rings: fetch the network servers, open the peer
    /// connection and join the relay. A ringing phone takes the caller's offer but sends nothing
    /// back. Nothing happens when a session exists or is starting, and a failure waits for
    /// `connectMedia` to try again.
    case prepareMedia
    /// The call was answered. Start the media session if it has none, and let this phone answer
    /// the caller's offer. A failure now ends the call.
    case connectMedia
    /// Reconnect the relay and restart the connection between the phones.
    case restartConnection
    /// The call is over. Tear everything down and tell the system. `server` says what to tell the
    /// server, if anything. `goodbye` is set when the call had connected and has its audio, so
    /// the ended sound plays before the system ends the call. It is never set in sleep mode.
    case finish(CallEndReason, server: CallServerEnd?, goodbye: CallGoodbye? = nil)
    /// Loop `CallSound.ringback`, or stop it.
    case ringback(isOn: Bool)
    /// The connected sound, and on the caller's phone the haptic, as an iPhone does.
    case playConnected(haptic: Bool)
    /// An incoming ring's row went away. Ask the server how the ring ended and send
    /// `.ended(.declinedElsewhere)` when this person declined on another device, or
    /// `.ended(.missed)` for anything else, a failed request included.
    case askRingOutcome(Int)
}

/// One call's phase and the facts its transitions depend on. Pure, so the call rules are
/// testable without a phone.
nonisolated struct CallMachine: Equatable, Sendable {
    static let connectTimeout: TimeInterval = 30
    /// Long enough for the partner to reopen the app after iOS closed it during the call and tap Rejoin.
    static let reconnectTimeout: TimeInterval = 60
    static let audioActivationTimeout: TimeInterval = 5
    /// How long an incoming ring whose row went away waits to hear how it ended. After that it
    /// ends as missed.
    static let ringOutcomeTimeout: TimeInterval = 1

    let direction: CallDirection
    /// This install's id (`p_device_id`), to tell this device from the person's others.
    let deviceID: UUID
    /// This person started the call, so their phone sends the offers. A call that rejoins a
    /// running call takes the side its person had in it.
    private(set) var isCaller: Bool
    /// The newest `LiveCall.devicesVersion` at which the server had this person in the call on this
    /// device. A newer row that names another device means the call moved there.
    private(set) var heldVersion: Int?
    /// The call the server and the relay know. It changes once, when `start_call` joins the
    /// couple's live call instead.
    private(set) var callID: UUID
    private(set) var phase: CallPhase = .ringing
    /// The server has the call, so ending it here must tell the server.
    private(set) var isRegistered: Bool
    /// The server's row for the call has existed, so a missing row now means the call ended.
    private(set) var hasSeenLiveCall: Bool
    private(set) var hasAudio = false
    /// An incoming ring's row went away, and the server has been asked how the ring ended.
    private var isAskingRingOutcome = false
    /// Numbers each question about how the ring ended, so an answer to an earlier one, asked before
    /// the row came back for a moment, is ignored.
    private var ringOutcomeAsk = 0
    /// The call connected for the first time and its sound has not played yet, because it plays
    /// only in the audio the system activated.
    private var isConnectedSoundDue = false
    /// This person paused their location and no relay answers, so a call that can't connect says that this is why.
    var isRelaySilent = false
    /// Sleep mode is on, so the call ends without a sound however it ends.
    private(set) var isSleeping = false
    /// When sleep mode's timer ends the call. Nil without a timer.
    private var sleepEndsAt: Date?
    /// The call ended after the two of them talked on it, so the questions after a call may ask.
    /// A declined, canceled or unanswered ring never talked.
    private(set) var didTalk = false

    /// An outgoing call, before `start_call` returns.
    static func outgoing(
        callID: UUID,
        deviceID: UUID,
        ringDeadline: Date
    ) -> (CallMachine, [CallEffect]) {
        let machine = CallMachine(
            direction: .outgoing,
            deviceID: deviceID,
            isCaller: true,
            callID: callID,
            isRegistered: false,
            hasSeenLiveCall: false
        )
        return (machine, [.startTimer(.ring, fireAt: ringDeadline)])
    }

    /// An incoming call. The server sends the push and the live row only after the call exists,
    /// so the media can start connecting while it rings.
    static func incoming(
        callID: UUID,
        deviceID: UUID,
        ringDeadline: Date
    ) -> (CallMachine, [CallEffect]) {
        let machine = CallMachine(
            direction: .incoming,
            deviceID: deviceID,
            isCaller: false,
            callID: callID,
            isRegistered: true,
            hasSeenLiveCall: true
        )
        return (machine, [.startTimer(.ring, fireAt: ringDeadline), .prepareMedia])
    }

    /// The caller hears the ringback while the partner's phone rings, once the system has
    /// activated the call's audio. Playing before that would activate the audio session itself.
    var isRingingBack: Bool {
        direction == .outgoing && phase == .ringing && hasAudio
    }

    mutating func reduce(_ event: CallEvent, now: Date) -> [CallEffect] {
        if case .ended = phase {
            return []
        }
        let wasRingingBack = isRingingBack
        let effects = transition(event, now: now)
        return audioEffects(wasRingingBack: wasRingingBack) + effects
    }

    /// The audio goes first, so the ringback stops before the work that follows a ring.
    private mutating func audioEffects(wasRingingBack: Bool) -> [CallEffect] {
        var effects: [CallEffect] = []
        if isRingingBack != wasRingingBack {
            effects.append(.ringback(isOn: isRingingBack))
        }
        if isConnectedSoundDue, case .active = phase {
            if hasAudio {
                isConnectedSoundDue = false
                effects.append(.playConnected(haptic: direction == .outgoing))
            }
        } else {
            // Too late once the call has dropped or ended. A reconnect plays nothing.
            isConnectedSoundDue = false
        }
        return effects
    }

    // swiftlint:disable:next cyclomatic_complexity
    private mutating func transition(_ event: CallEvent, now: Date) -> [CallEffect] {
        switch event {
        case let .registered(started):
            return register(started, now: now)
        case let .answered(devicesVersion):
            guard phase == .ringing else { return [] }
            heldVersion = max(heldVersion ?? devicesVersion, devicesVersion)
            return beginConnecting(now: now) + audioTimer(now: now)
        case let .liveCall(row):
            return observe(row, now: now)
        case .connected:
            return connect(now: now)
        case .connectionLost:
            return loseConnection(now: now)
        case .partnerReturned:
            // The partner's phone is back, so its new connection gets the full time to come up.
            guard case .reconnecting = phase else { return [] }
            return [.startTimer(.reconnect, fireAt: now + Self.reconnectTimeout)]
        case .audioActivated:
            hasAudio = true
            return [.cancelTimer(.audioActivation)]
        case .audioDeactivated:
            hasAudio = false
            return []
        case .audioLost:
            return loseAudio(now: now)
        case .hangUp:
            return finish(.hungUp, server: serverEnd, isHere: true)
        case let .ended(reason):
            return finish(reason, server: nil)
        case let .ringOutcome(outcome, ask):
            guard isAskingRingOutcome, ask == ringOutcomeAsk, phase == .ringing else { return [] }
            return finish(endReason(for: outcome), server: nil)
        case let .sleepChanged(isOn, endsAt):
            return changeSleep(isOn: isOn, endsAt: endsAt, now: now)
        case let .failed(failure):
            // A ring that fails here was not declined, so the caller learns the phone could not take it.
            let server = serverEnd == .decline ? CallServerEnd.couldNotAnswer : serverEnd
            return finish(.failed(failure), server: server)
        case let .startUnconfirmed(failure):
            // Ending a call the server never started does nothing, and it stops the partner's
            // phone ringing when the server did start it.
            return finish(.failed(failure), server: .end)
        case let .timerFired(timer):
            return fire(timer, now: now)
        }
    }

    private mutating func loseAudio(now: Date) -> [CallEffect] {
        guard hasAudio else { return [] }
        hasAudio = false
        return [.startTimer(.audioActivation, fireAt: now + Self.audioActivationTimeout)]
    }

    /// `endsAt` is on this phone's clock (`CallSleepWire`). A time that has already passed arms no
    /// timer. It comes from a partner's phone whose own timer ran out as it said its mode again,
    /// and that phone ends the call.
    private mutating func changeSleep(isOn: Bool, endsAt: Date?, now: Date) -> [CallEffect] {
        isSleeping = isOn
        sleepEndsAt = isOn ? endsAt.flatMap { $0 > now ? $0 : nil } : nil
        guard let sleepEndsAt else { return [.cancelTimer(.sleep)] }
        return [.startTimer(.sleep, fireAt: sleepEndsAt)]
    }

    private mutating func connect(now: Date) -> [CallEffect] {
        switch phase {
        case .connecting:
            phase = .active(since: now)
            isConnectedSoundDue = true
            // The system has activated an outgoing call's audio by the time it connects.
            return [.cancelTimer(.connect)] + (direction == .outgoing ? audioTimer(now: now) : [])
        case .ringing where direction == .outgoing:
            // A ringing phone answers only after its person did, and its answer can reach the
            // caller before the server's row says so.
            phase = .active(since: now)
            isConnectedSoundDue = true
            return [.cancelTimer(.ring)] + audioTimer(now: now)
        case let .reconnecting(since):
            phase = .active(since: since)
            return [.cancelTimer(.reconnect)]
        default:
            return []
        }
    }

    private mutating func loseConnection(now: Date) -> [CallEffect] {
        switch phase {
        case let .active(since):
            phase = .reconnecting(since: since)
            return [.startTimer(.reconnect, fireAt: now + Self.reconnectTimeout), .restartConnection]
        case .connecting:
            return [.restartConnection]
        default:
            return []
        }
    }

    private mutating func register(_ started: StartedCall, now: Date) -> [CallEffect] {
        guard !isRegistered else { return [] }
        isRegistered = true
        heldVersion = max(heldVersion ?? started.devicesVersion, started.devicesVersion)
        if started.callID != callID {
            // A ring that moved here already had its row, so its row going away ends it.
            hasSeenLiveCall = true
            callID = started.callID
        }
        switch started.outcome {
        case .ringing:
            return [.prepareMedia]
        case .answered:
            isCaller = false
            hasSeenLiveCall = true
            return beginConnecting(now: now)
        case let .rejoined(asCaller, since):
            // The partner's phone is still in the call and waits for this one to connect again.
            isCaller = asCaller
            hasSeenLiveCall = true
            phase = .reconnecting(since: since)
            return [
                .cancelTimer(.ring),
                .startTimer(.reconnect, fireAt: now + Self.reconnectTimeout),
                .connectMedia,
            ] + audioTimer(now: now)
        }
    }

    private mutating func observe(_ row: LiveCall?, now: Date) -> [CallEffect] {
        guard let row, row.callID == callID else {
            return rowWentAway(now: now)
        }
        // A missing row was a stale read, so the call still rings and the answer about how it
        // ended no longer counts.
        let stopAsking: [CallEffect] = isAskingRingOutcome ? [.cancelTimer(.ringOutcome)] : []
        isAskingRingOutcome = false
        return stopAsking + follow(row, now: now)
    }

    private mutating func follow(_ row: LiveCall, now: Date) -> [CallEffect] {
        hasSeenLiveCall = true
        if let holder = isCaller ? row.callerDeviceID : row.calleeDeviceID {
            if holder == deviceID {
                let previous = heldVersion
                heldVersion = max(heldVersion ?? row.devicesVersion, row.devicesVersion)
                if let previous, row.devicesVersion > previous, case .reconnecting = phase {
                    // The partner's side moved to a new device, which gets the full time to connect.
                    return [.startTimer(.reconnect, fireAt: now + Self.reconnectTimeout)]
                }
            } else if direction == .incoming, phase == .ringing {
                return finish(.answeredElsewhere, server: nil)
            } else if let heldVersion, row.devicesVersion > heldVersion {
                // A live query can still hold a row from before this device took the call, which
                // names the old device with an older version.
                return finish(.movedElsewhere, server: nil)
            }
        }
        guard row.state == .active, phase == .ringing, direction == .outgoing, row.callerDeviceID == deviceID else {
            return []
        }
        // An incoming call's own answer moves the phase through `.answered`.
        return beginConnecting(now: now)
    }

    /// The server deletes the row whenever a call ends, however it ended.
    private mutating func rowWentAway(now: Date) -> [CallEffect] {
        guard hasSeenLiveCall else { return [] }
        switch (phase, direction) {
        case (.ringing, .outgoing), (.ringing, .incoming):
            // The row goes away the same for every way a ring ends. Only the person called can
            // tell a decline on their other device from a miss, and only the caller can be told
            // that no phone of the partner's could ring. The phone rings on until the server says
            // which, or `ringOutcomeTimeout` passes.
            guard !isAskingRingOutcome else { return [] }
            isAskingRingOutcome = true
            ringOutcomeAsk += 1
            return [.startTimer(.ringOutcome, fireAt: now + Self.ringOutcomeTimeout), .askRingOutcome(ringOutcomeAsk)]
        default:
            return finish(.hungUp, server: nil)
        }
    }

    private mutating func fire(_ timer: CallTimer, now: Date) -> [CallEffect] {
        switch (timer, phase) {
        case (.sleep, .active), (.sleep, .reconnecting):
            guard isSleeping, let sleepEndsAt else { return [] }
            // A timer can fire early or belong to a time the couple has since changed, so the
            // date decides.
            guard now >= sleepEndsAt else { return [.startTimer(.sleep, fireAt: sleepEndsAt)] }
            return finish(.hungUp, server: serverEnd)
        // Only an incoming ring waits to hear how it ended, and without an answer it was missed.
        case (.ring, .ringing):
            return ringRanOut()
        case (.ringOutcome, .ringing) where isAskingRingOutcome:
            return finish(endReason(for: nil), server: nil)
        case (.connect, .connecting), (.reconnect, .reconnecting):
            return finish(.failed(isRelaySilent ? .relayUnavailable : .couldNotConnect), server: serverEnd)
        case (.audioActivation, _) where !hasAudio:
            return finish(.failed(.other), server: serverEnd)
        default:
            return []
        }
    }

    /// How the ring that just lost its row ended for this person, from the server's answer.
    private func endReason(for outcome: CallBackend.RingOutcome?) -> CallEndReason {
        switch (direction, outcome) {
        case (.outgoing, .unreachable): .couldNotRing
        case (.outgoing, .couldNotAnswer): .partnerCouldNotAnswer
        case (.outgoing, _): .noAnswer
        case (.incoming, .declinedElsewhere): .declinedElsewhere
        case (.incoming, _): .missed
        }
    }

    /// A caller cancels on the server so the partner's phone stops too. The server ends an
    /// unanswered incoming call on its own.
    private mutating func ringRanOut() -> [CallEffect] {
        switch direction {
        case .outgoing:
            finish(.noAnswer, server: isRegistered ? .end : nil)
        case .incoming:
            finish(.missed, server: nil)
        }
    }

    private mutating func beginConnecting(now: Date) -> [CallEffect] {
        phase = .connecting
        return [
            .cancelTimer(.ring),
            .startTimer(.connect, fireAt: now + Self.connectTimeout),
            .connectMedia,
        ]
    }

    private func audioTimer(now: Date) -> [CallEffect] {
        hasAudio ? [] : [.startTimer(.audioActivation, fireAt: now + Self.audioActivationTimeout)]
    }

    private mutating func finish(
        _ reason: CallEndReason,
        server: CallServerEnd?,
        isHere: Bool = false
    ) -> [CallEffect] {
        let hasTalked = phase.isUnderWay
        didTalk = hasTalked
        // The person goes on talking on their other device, so nothing here sounds like an end. In
        // sleep mode no end makes a sound, because someone may be asleep.
        let goodbye: CallGoodbye? = hasTalked && hasAudio && reason != .movedElsewhere && !isSleeping
            ? (isHere ? .hungUpHere : .endedThere) : nil
        // An end nobody tapped for in sleep mode came while they slept.
        let server = server == .end && isSleeping && !isHere ? CallServerEnd.endAsleep : server
        phase = .ended(reason)
        return [.finish(reason, server: server, goodbye: goodbye)]
    }

    /// Declining stops an incoming ring. Everything else that the server knows about ends.
    private var serverEnd: CallServerEnd? {
        guard isRegistered else { return nil }
        return direction == .incoming && phase == .ringing ? .decline : .end
    }
}
