import Foundation
import Testing
@testable import PaeoniaApp

struct CallMachineTests {
    private let callID = UUID()
    private let deviceID = UUID()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func outgoing() -> CallMachine {
        CallMachine.outgoing(callID: callID, deviceID: deviceID, ringDeadline: start + 50).0
    }

    private func incoming() -> CallMachine {
        CallMachine.incoming(callID: callID, deviceID: deviceID, ringDeadline: start + 50).0
    }

    /// The server's row. The caller is on this test's device unless `callerOn` says otherwise.
    private func row(
        _ state: LiveCall.State, id: UUID? = nil, callerOn caller: UUID? = nil, answeredOn device: UUID? = nil,
        version: Int = 1
    ) -> LiveCall {
        LiveCall(
            callID: id ?? callID,
            callerUserID: UUID(),
            calleeUserID: UUID(),
            state: state,
            isVideo: false,
            callerDeviceID: caller ?? deviceID,
            calleeDeviceID: device,
            devicesVersion: version,
            ringExpiresAt: start + 45
        )
    }

    /// What `start_call` returned, for this test's call unless `id` says otherwise.
    private func started(_ outcome: StartedCall.Outcome, id: UUID? = nil, version: Int = 1) -> CallEvent {
        .registered(StartedCall(callID: id ?? callID, outcome: outcome, devicesVersion: version))
    }

    @Test func outgoingCallConnectsAfterThePartnerAnswers() {
        var machine = outgoing()
        _ = machine.reduce(started(.ringing), now: start)
        _ = machine.reduce(.liveCall(row(.ringing)), now: start + 1)
        #expect(machine.phase == .ringing)

        let answered = machine.reduce(.liveCall(row(.active, answeredOn: UUID())), now: start + 5)
        #expect(machine.phase == .connecting)
        #expect(answered.contains(.cancelTimer(.ring)))
        #expect(answered.contains(.connectMedia))

        let connected = machine.reduce(.connected, now: start + 7)
        #expect(machine.phase == .active(since: start + 7))
        #expect(connected.contains(.startTimer(.audioActivation, fireAt: start + 12)))
    }

    @Test func bothPhonesStartTheirMediaWhileTheCallRingsAndAnswerOnlyAfterTheAnswer() {
        // The relay ticket and the network servers need the server's call, so the caller waits for it.
        #expect(CallMachine.outgoing(callID: callID, deviceID: deviceID, ringDeadline: start + 50).1 == [
            .startTimer(.ring, fireAt: start + 50),
        ])
        var calling = outgoing()
        #expect(calling.reduce(started(.ringing), now: start) == [.prepareMedia])

        let (ringing, effects) = CallMachine.incoming(callID: callID, deviceID: deviceID, ringDeadline: start + 50)
        #expect(effects.contains(.prepareMedia))
        #expect(!effects.contains(.connectMedia))
        var answering = ringing
        #expect(answering.reduce(.answered(devicesVersion: 2), now: start + 3).contains(.connectMedia))

        // Calling while the partner's call rings answers it at once.
        var joining = outgoing()
        let joined = joining.reduce(started(.answered, id: UUID(), version: 2), now: start)
        #expect(joined.contains(.connectMedia))
        #expect(!joined.contains(.prepareMedia))
    }

    @Test func anOutgoingCallThatConnectsBeforeTheServerSaysSoWasAnswered() {
        var machine = outgoing()
        _ = machine.reduce(started(.ringing), now: start)
        _ = machine.reduce(.liveCall(row(.ringing)), now: start + 1)
        _ = machine.reduce(.audioActivated, now: start + 2)

        let connected = machine.reduce(.connected, now: start + 6)
        #expect(machine.phase == .active(since: start + 6))
        #expect(connected.first == .ringback(isOn: false))
        #expect(connected.contains(.cancelTimer(.ring)))
        #expect(connected.contains(.playConnected(haptic: true)))

        // The live query catches up later and changes nothing.
        #expect(machine.reduce(.liveCall(row(.active, answeredOn: UUID())), now: start + 9).isEmpty)
        #expect(machine.phase == .active(since: start + 6))

        // A ringing phone holds its answer, so a connection there is not an answer.
        var ringing = incoming()
        #expect(ringing.reduce(.connected, now: start + 1).isEmpty)
        #expect(ringing.phase == .ringing)
    }

    @Test func reconnectingKeepsTheCallTimeAndGivesUpAfterTheTimer() {
        var machine = outgoing()
        _ = machine.reduce(started(.ringing), now: start)
        _ = machine.reduce(.liveCall(row(.active)), now: start + 5)
        _ = machine.reduce(.connected, now: start + 7)
        #expect(machine.reduce(.partnerReturned, now: start + 8).isEmpty)

        let lost = machine.reduce(.connectionLost, now: start + 60)
        #expect(machine.phase == .reconnecting(since: start + 7))
        #expect(lost.contains(.restartConnection))
        #expect(lost.contains(.startTimer(.reconnect, fireAt: start + 120)))

        // The partner's app came back after iOS closed it, so the new connection gets its own 60 seconds.
        #expect(machine.reduce(.partnerReturned, now: start + 65) == [.startTimer(.reconnect, fireAt: start + 125)])

        _ = machine.reduce(.connected, now: start + 70)
        #expect(machine.phase == .active(since: start + 7))

        _ = machine.reduce(.connectionLost, now: start + 80)
        let effects = machine.reduce(.timerFired(.reconnect), now: start + 110)
        #expect(machine.phase == .ended(.failed(.couldNotConnect)))
        #expect(effects == [.finish(.failed(.couldNotConnect), server: .end)])
    }

    @Test func aCallThatCantConnectBecauseOfAPauseSaysSo() {
        var machine = outgoing()
        _ = machine.reduce(started(.ringing), now: start)
        machine.isRelaySilent = true
        _ = machine.reduce(.liveCall(row(.active)), now: start + 5)
        _ = machine.reduce(.timerFired(.connect), now: start + 35)
        #expect(machine.phase == .ended(.failed(.relayUnavailable)))
    }

    @Test func aMissingRowEndsTheCallOnlyAfterTheRowWasSeen() {
        var machine = outgoing()
        _ = machine.reduce(started(.ringing), now: start)
        // The live query can still hold the result from before `start_call`.
        #expect(machine.reduce(.liveCall(nil), now: start + 1).isEmpty)
        #expect(machine.phase == .ringing)

        _ = machine.reduce(.liveCall(row(.ringing)), now: start + 2)
        let effects = machine.reduce(.liveCall(nil), now: start + 30)
        #expect(effects == [.startTimer(.ringOutcome, fireAt: start + 31), .askRingOutcome(1)])
        #expect(machine.phase == .ringing)
    }

    @Test func anOutgoingRingWhoseRowGoesAwayAsksIfThePartnerCouldBeRung() {
        var unreachable = outgoing()
        _ = unreachable.reduce(started(.ringing), now: start)
        _ = unreachable.reduce(.liveCall(row(.ringing)), now: start + 1)
        _ = unreachable.reduce(.liveCall(nil), now: start + 5)
        let ended = unreachable.reduce(.ringOutcome(.unreachable, ask: 1), now: start + 5.3)
        #expect(ended == [.finish(.couldNotRing, server: nil)])
        #expect(unreachable.phase == .ended(.couldNotRing))
        #expect(unreachable.reduce(.timerFired(.ringOutcome), now: start + 6).isEmpty)

        // The caller cannot tell a decline from a ring that ran out, and a failed request is no answer.
        for outcome: CallBackend.RingOutcome? in [.missed, nil] {
            var machine = outgoing()
            _ = machine.reduce(started(.ringing), now: start)
            _ = machine.reduce(.liveCall(row(.ringing)), now: start + 1)
            _ = machine.reduce(.liveCall(nil), now: start + 5)
            #expect(
                machine.reduce(.ringOutcome(outcome, ask: 1), now: start + 5.3) == [.finish(.noAnswer, server: nil)]
            )
        }

        var refused = outgoing()
        _ = refused.reduce(started(.ringing), now: start)
        _ = refused.reduce(.liveCall(row(.ringing)), now: start + 1)
        _ = refused.reduce(.liveCall(nil), now: start + 5)
        #expect(
            refused.reduce(.ringOutcome(.couldNotAnswer, ask: 1), now: start + 5.3)
                == [.finish(.partnerCouldNotAnswer, server: nil)]
        )

        var silent = outgoing()
        _ = silent.reduce(started(.ringing), now: start)
        _ = silent.reduce(.liveCall(row(.ringing)), now: start + 1)
        _ = silent.reduce(.liveCall(nil), now: start + 5)
        #expect(silent.reduce(.timerFired(.ringOutcome), now: start + 6) == [.finish(.noAnswer, server: nil)])
    }

    @Test func anIncomingCallAnsweredOnAnotherDeviceStopsRingingHere() {
        var machine = incoming()
        #expect(machine.reduce(.liveCall(row(.active, answeredOn: deviceID)), now: start + 2).isEmpty)
        #expect(machine.phase == .ringing)

        let effects = machine.reduce(.liveCall(row(.active, answeredOn: UUID())), now: start + 2)
        #expect(machine.phase == .ended(.answeredElsewhere))
        #expect(effects == [.finish(.answeredElsewhere, server: nil)])
    }

    @Test func anIncomingRingWhoseRowGoesAwayAsksHowItEnded() {
        // The row goes away the same for a decline on the person's other device, a cancel and a
        // ring that ran out, so the phone rings on until the server says which.
        var declined = incoming()
        let asked = declined.reduce(.liveCall(nil), now: start + 10)
        #expect(asked == [.startTimer(.ringOutcome, fireAt: start + 11), .askRingOutcome(1)])
        #expect(declined.phase == .ringing)
        // The ring watch reads the missing row again while the answer is on its way.
        #expect(declined.reduce(.liveCall(nil), now: start + 10.5).isEmpty)
        let ended = declined.reduce(.ringOutcome(.declinedElsewhere, ask: 1), now: start + 10.6)
        #expect(ended == [.finish(.declinedElsewhere, server: nil)])
        #expect(declined.reduce(.timerFired(.ringOutcome), now: start + 11).isEmpty)
        #expect(declined.phase == .ended(.declinedElsewhere))

        var missed = incoming()
        _ = missed.reduce(.liveCall(nil), now: start + 10)
        let missedEnd = missed.reduce(.ringOutcome(.missed, ask: 1), now: start + 10.2)
        #expect(missedEnd == [.finish(.missed, server: nil)])

        // A server that does not answer in time leaves a missed call.
        var unanswered = incoming()
        _ = unanswered.reduce(.liveCall(nil), now: start + 10)
        #expect(unanswered.reduce(.timerFired(.ringOutcome), now: start + 11) == [.finish(.missed, server: nil)])
        #expect(unanswered.phase == .ended(.missed))

        // A missing row that comes back was a stale read: the call still rings, and a late answer
        // or the timer cannot end it, even once it is answered.
        var stale = incoming()
        _ = stale.reduce(.liveCall(nil), now: start + 10)
        #expect(stale.reduce(.liveCall(row(.ringing)), now: start + 10.2) == [.cancelTimer(.ringOutcome)])
        #expect(stale.reduce(.ringOutcome(.missed, ask: 1), now: start + 10.4).isEmpty)
        #expect(stale.reduce(.timerFired(.ringOutcome), now: start + 11).isEmpty)
        #expect(stale.phase == .ringing)

        // The row goes away again, and the answer to the first question arrives after the second
        // was asked. Only the second answer counts.
        let askedAgain = stale.reduce(.liveCall(nil), now: start + 12)
        #expect(askedAgain == [.startTimer(.ringOutcome, fireAt: start + 13), .askRingOutcome(2)])
        #expect(stale.reduce(.ringOutcome(.missed, ask: 1), now: start + 12.2).isEmpty)
        let declinedNow = stale.reduce(.ringOutcome(.declinedElsewhere, ask: 2), now: start + 12.4)
        #expect(declinedNow == [.finish(.declinedElsewhere, server: nil)])
    }

    @Test func hangingUpDeclinesARingAndEndsAnAnsweredCall() {
        var ringing = incoming()
        #expect(ringing.reduce(.hangUp, now: start) == [.finish(.hungUp, server: .decline)])

        var answered = incoming()
        _ = answered.reduce(.answered(devicesVersion: 2), now: start)
        #expect(answered.reduce(.hangUp, now: start + 1) == [.finish(.hungUp, server: .end)])

        // The server never heard of a call that `start_call` has not returned for.
        var unregistered = outgoing()
        #expect(unregistered.reduce(.hangUp, now: start) == [.finish(.hungUp, server: nil)])
    }

    @Test func aRingThatFailsHereTellsTheCallerItCouldNotBeTakenInsteadOfDeclining() {
        var ringing = incoming()
        #expect(
            ringing.reduce(.failed(.microphoneDenied), now: start)
                == [.finish(.failed(.microphoneDenied), server: .couldNotAnswer)]
        )
    }

    @Test func onlyACallThatConnectedEndsHavingTalked() {
        var declined = incoming()
        _ = declined.reduce(.hangUp, now: start)
        #expect(!declined.didTalk)

        var canceled = outgoing()
        _ = canceled.reduce(started(.ringing), now: start)
        _ = canceled.reduce(.hangUp, now: start + 3)
        #expect(!canceled.didTalk)

        var talked = incoming()
        _ = talked.reduce(.answered(devicesVersion: 2), now: start)
        _ = talked.reduce(.connected, now: start + 1)
        _ = talked.reduce(.hangUp, now: start + 60)
        #expect(talked.didTalk)
    }

    @Test func aStartWithoutAnAnswerStillEndsTheCallOnTheServer() {
        // A refusal means the server has no call, but a lost answer may hide one that rings.
        var refused = outgoing()
        #expect(refused.reduce(.failed(.other), now: start) == [.finish(.failed(.other), server: nil)])

        var unconfirmed = outgoing()
        let effects = unconfirmed.reduce(.startUnconfirmed(.offline), now: start)
        #expect(effects == [.finish(.failed(.offline), server: .end)])
        #expect(unconfirmed.phase == .ended(.failed(.offline)))
    }

    @Test func nothingMovesAfterTheCallEnded() {
        var machine = incoming()
        _ = machine.reduce(.ended(.missed), now: start)
        #expect(machine.reduce(.answered(devicesVersion: 2), now: start + 1).isEmpty)
        #expect(machine.reduce(.connected, now: start + 2).isEmpty)
        #expect(machine.reduce(.timerFired(.ring), now: start + 60).isEmpty)
        #expect(machine.phase == .ended(.missed))
    }

    @Test func aCallWithoutSystemAudioFails() {
        var silent = incoming()
        let answered = silent.reduce(.answered(devicesVersion: 2), now: start)
        #expect(answered.contains(.startTimer(.audioActivation, fireAt: start + 5)))
        let timedOut = silent.reduce(.timerFired(.audioActivation), now: start + 5)
        #expect(timedOut == [.finish(.failed(.other), server: .end)])

        var heard = incoming()
        _ = heard.reduce(.answered(devicesVersion: 2), now: start)
        #expect(heard.reduce(.audioActivated, now: start + 1) == [.cancelTimer(.audioActivation)])
        #expect(heard.reduce(.timerFired(.audioActivation), now: start + 5).isEmpty)
        #expect(heard.phase == .connecting)
    }

    @Test func aCallThatLosesItsAudioFailsUnlessTheAudioComesBack() {
        var lost = incoming()
        _ = lost.reduce(.answered(devicesVersion: 2), now: start)
        _ = lost.reduce(.audioActivated, now: start + 1)
        _ = lost.reduce(.connected, now: start + 2)
        #expect(lost.reduce(.audioLost, now: start + 60) == [.startTimer(.audioActivation, fireAt: start + 65)])
        var restored = lost
        #expect(restored.reduce(.audioActivated, now: start + 61) == [.cancelTimer(.audioActivation)])
        #expect(restored.reduce(.timerFired(.audioActivation), now: start + 65).isEmpty)
        let timedOut = lost.reduce(.timerFired(.audioActivation), now: start + 65)
        #expect(timedOut == [.finish(.failed(.other), server: .end)])

        var silent = incoming()
        #expect(silent.reduce(.audioLost, now: start).isEmpty)
    }

    @Test func startingWhileThePartnersCallRingsJoinsTheirCall() {
        var machine = outgoing()
        let partnersCall = UUID()
        let effects = machine.reduce(started(.answered, id: partnersCall, version: 2), now: start)
        #expect(machine.callID == partnersCall)
        #expect(machine.phase == .connecting)
        #expect(effects.contains(.connectMedia))

        // Their row, active with this phone's answer, keeps the call going.
        _ = machine.reduce(.liveCall(row(.active, id: partnersCall, answeredOn: deviceID)), now: start + 1)
        #expect(machine.phase == .connecting)
    }

    @Test func startingDuringARunningCallRejoinsItWithItsTimeAndSide() {
        var machine = outgoing()
        let running = UUID()
        let effects = machine.reduce(started(.rejoined(asCaller: false, since: start - 300), id: running), now: start)
        #expect(machine.callID == running)
        #expect(!machine.isCaller)
        #expect(machine.phase == .reconnecting(since: start - 300))
        #expect(effects.contains(.connectMedia))
        #expect(effects.contains(.startTimer(.reconnect, fireAt: start + 60)))

        _ = machine.reduce(.connected, now: start + 2)
        #expect(machine.phase == .active(since: start - 300))

        var lost = outgoing()
        _ = lost.reduce(started(.rejoined(asCaller: true, since: start), id: running), now: start)
        let gaveUp = lost.reduce(.timerFired(.reconnect), now: start + 60)
        #expect(gaveUp == [.finish(.failed(.couldNotConnect), server: .end)])
    }

    @Test func aCallThatMovesToAnotherDeviceEndsHereButARowFromBeforeTheMoveDoesNot() {
        var phone = outgoing()
        _ = phone.reduce(started(.ringing), now: start)
        _ = phone.reduce(.liveCall(row(.active, answeredOn: UUID(), version: 2)), now: start + 5)
        _ = phone.reduce(.audioActivated, now: start + 5)
        _ = phone.reduce(.connected, now: start + 6)
        let ipad = UUID()
        let movedRow = row(.active, callerOn: ipad, answeredOn: UUID(), version: 3)
        let moved = phone.reduce(.liveCall(movedRow), now: start + 60)
        // The person goes on talking on the iPad, so the phone plays no goodbye.
        #expect(moved == [.finish(.movedElsewhere, server: nil)])

        // The iPad's live query can still hold the row that names the phone.
        var taking = CallMachine.outgoing(callID: UUID(), deviceID: ipad, ringDeadline: start + 110).0
        _ = taking.reduce(started(.rejoined(asCaller: true, since: start + 5), version: 3), now: start + 60)
        #expect(taking.reduce(.liveCall(row(.active, answeredOn: UUID(), version: 2)), now: start + 61).isEmpty)
        #expect(taking.phase == .reconnecting(since: start + 5))
        // No row follows the iPad's own start, and the call moves back to the phone.
        let back = taking.reduce(.liveCall(row(.active, answeredOn: UUID(), version: 4)), now: start + 90)
        #expect(back == [.finish(.movedElsewhere, server: nil)])
    }

    @Test func thePartnersMoveToANewDeviceGivesTheirConnectionTheFullTime() {
        var machine = incoming()
        _ = machine.reduce(.answered(devicesVersion: 2), now: start)
        _ = machine.reduce(.connected, now: start + 1)
        _ = machine.reduce(.connectionLost, now: start + 60)
        // The caller's side moved, and this phone's side still names this phone.
        let callerMoved = row(.active, callerOn: UUID(), answeredOn: deviceID, version: 3)
        let moved = machine.reduce(.liveCall(callerMoved), now: start + 85)
        #expect(moved == [.startTimer(.reconnect, fireAt: start + 145)])
    }

    @Test func aCallerDoesNotConnectOnARowThatNamesItsOtherDevice() {
        var phone = outgoing()
        // The iPad took the ring, and the partner answered, before this phone's start returned.
        let taken = row(.active, callerOn: UUID(), answeredOn: UUID(), version: 3)
        #expect(phone.reduce(.liveCall(taken), now: start + 1).isEmpty)
        _ = phone.reduce(started(.ringing), now: start + 2)
        #expect(phone.reduce(.liveCall(taken), now: start + 3) == [.finish(.movedElsewhere, server: nil)])
    }

    @Test func aRingMovedHereEndsWhenItsRowGoesAway() {
        var ipad = outgoing()
        _ = ipad.reduce(started(.ringing, id: UUID(), version: 2), now: start)
        #expect(ipad.reduce(.liveCall(nil), now: start + 10) == [
            .startTimer(.ringOutcome, fireAt: start + 11), .askRingOutcome(1),
        ])
        #expect(ipad.reduce(.ringOutcome(.missed, ask: 1), now: start + 10) == [.finish(.noAnswer, server: nil)])
    }

    @Test func theRingTimerEndsAnUnansweredCall() {
        var calling = outgoing()
        _ = calling.reduce(started(.ringing), now: start)
        #expect(calling.reduce(.timerFired(.ring), now: start + 50) == [.finish(.noAnswer, server: .end)])

        var ringing = incoming()
        #expect(ringing.reduce(.timerFired(.ring), now: start + 50) == [.finish(.missed, server: nil)])
    }

    @Test func theCallerHearsTheRingbackOnlyWhileRingingInTheCallsAudio() {
        var machine = outgoing()
        #expect(machine.reduce(started(.ringing), now: start) == [.prepareMedia])
        #expect(machine.reduce(.audioActivated, now: start + 1).first == .ringback(isOn: true))
        #expect(machine.reduce(.audioDeactivated, now: start + 2) == [.ringback(isOn: false)])
        _ = machine.reduce(.audioActivated, now: start + 3)

        let answered = machine.reduce(.liveCall(row(.active)), now: start + 5)
        #expect(answered.first == .ringback(isOn: false))
        #expect(answered.contains(.connectMedia))

        var hungUp = outgoing()
        _ = hungUp.reduce(.audioActivated, now: start)
        #expect(hungUp.reduce(.hangUp, now: start + 1) == [.ringback(isOn: false), .finish(.hungUp, server: nil)])

        var ringing = incoming()
        #expect(ringing.reduce(.audioActivated, now: start) == [.cancelTimer(.audioActivation)])
    }

    @Test func theConnectedSoundPlaysOnceWhenTheCallFirstConnectsWithAudio() {
        var machine = incoming()
        _ = machine.reduce(.answered(devicesVersion: 2), now: start)
        #expect(!machine.reduce(.connected, now: start + 1).contains(.playConnected(haptic: false)))
        #expect(machine.reduce(.audioActivated, now: start + 2).contains(.playConnected(haptic: false)))

        _ = machine.reduce(.connectionLost, now: start + 30)
        #expect(!machine.reduce(.connected, now: start + 32).contains(.playConnected(haptic: false)))

        // A call that drops before its audio arrives stays quiet when it reconnects.
        var dropped = incoming()
        _ = dropped.reduce(.answered(devicesVersion: 2), now: start)
        _ = dropped.reduce(.connected, now: start + 1)
        _ = dropped.reduce(.connectionLost, now: start + 2)
        _ = dropped.reduce(.audioActivated, now: start + 3)
        #expect(!dropped.reduce(.connected, now: start + 4).contains(.playConnected(haptic: false)))

        // Only the caller's phone taps when the partner answers, as an iPhone does.
        var calling = outgoing()
        _ = calling.reduce(started(.ringing), now: start)
        _ = calling.reduce(.audioActivated, now: start + 1)
        _ = calling.reduce(.liveCall(row(.active)), now: start + 5)
        #expect(calling.reduce(.connected, now: start + 6).contains(.playConnected(haptic: true)))
    }

    @Test func theEndedSoundPlaysOnlyAfterTalkingAndTheHapticOnlyWhenThePartnerEnds() {
        func talking() -> CallMachine {
            var machine = incoming()
            _ = machine.reduce(.answered(devicesVersion: 2), now: start)
            _ = machine.reduce(.audioActivated, now: start + 1)
            _ = machine.reduce(.connected, now: start + 2)
            return machine
        }

        var hungUp = talking()
        #expect(hungUp.reduce(.hangUp, now: start + 60) == [.finish(.hungUp, server: .end, goodbye: .hungUpHere)])

        var partnerHungUp = talking()
        #expect(partnerHungUp.reduce(.liveCall(nil), now: start + 60) == [
            .finish(.hungUp, server: nil, goodbye: .endedThere),
        ])

        var dropped = talking()
        _ = dropped.reduce(.connectionLost, now: start + 60)
        #expect(dropped.reduce(.timerFired(.reconnect), now: start + 90) == [
            .finish(.failed(.couldNotConnect), server: .end, goodbye: .endedThere),
        ])

        // A call that never connected ends without a goodbye.
        var connecting = incoming()
        _ = connecting.reduce(.answered(devicesVersion: 2), now: start)
        _ = connecting.reduce(.audioActivated, now: start + 1)
        #expect(connecting.reduce(.hangUp, now: start + 2) == [.finish(.hungUp, server: .end)])
    }

    /// An answered call with its audio, two seconds in.
    private func talkingCall() -> CallMachine {
        var machine = incoming()
        _ = machine.reduce(.answered(devicesVersion: 2), now: start)
        _ = machine.reduce(.audioActivated, now: start + 1)
        _ = machine.reduce(.connected, now: start + 2)
        return machine
    }

    @Test func aCallInSleepModeEndsWithoutASound() {
        func sleeping() -> CallMachine {
            var machine = talkingCall()
            _ = machine.reduce(.sleepChanged(isOn: true, endsAt: nil), now: start + 10)
            return machine
        }

        var hungUp = sleeping()
        #expect(hungUp.reduce(.hangUp, now: start + 60) == [.finish(.hungUp, server: .end)])

        var partnerHungUp = sleeping()
        #expect(partnerHungUp.reduce(.liveCall(nil), now: start + 60) == [.finish(.hungUp, server: nil)])

        // Nobody tapped End, so the server hears the call ended while they slept.
        var dropped = sleeping()
        _ = dropped.reduce(.connectionLost, now: start + 60)
        #expect(dropped.reduce(.timerFired(.reconnect), now: start + 120) == [
            .finish(.failed(.couldNotConnect), server: .endAsleep),
        ])

        // Awake again, the call ends with its sound.
        var awake = sleeping()
        #expect(awake.reduce(.sleepChanged(isOn: false, endsAt: nil), now: start + 30) == [.cancelTimer(.sleep)])
        #expect(awake.reduce(.hangUp, now: start + 60) == [.finish(.hungUp, server: .end, goodbye: .hungUpHere)])
    }

    @Test func sleepModesTimerEndsTheCallAsAsleep() {
        let endsAt = start + 1_800
        var machine = talkingCall()
        #expect(machine.reduce(.sleepChanged(isOn: true, endsAt: endsAt), now: start + 10) == [
            .startTimer(.sleep, fireAt: endsAt),
        ])
        // A timer that fires early waits for the time itself.
        #expect(machine.reduce(.timerFired(.sleep), now: endsAt - 5) == [.startTimer(.sleep, fireAt: endsAt)])
        #expect(machine.reduce(.timerFired(.sleep), now: endsAt) == [.finish(.hungUp, server: .endAsleep)])

        // A timer the couple took off ends nothing.
        var untimed = talkingCall()
        _ = untimed.reduce(.sleepChanged(isOn: true, endsAt: endsAt), now: start + 10)
        #expect(untimed.reduce(.sleepChanged(isOn: true, endsAt: nil), now: start + 20) == [.cancelTimer(.sleep)])
        #expect(untimed.reduce(.timerFired(.sleep), now: endsAt).isEmpty)

        // A time that has already passed, from a partner's phone whose own timer just ran out, ends nothing here.
        var skewed = talkingCall()
        #expect(skewed.reduce(.sleepChanged(isOn: true, endsAt: start - 60), now: start + 10) == [.cancelTimer(.sleep)])
        #expect(skewed.reduce(.timerFired(.sleep), now: start + 11).isEmpty)
    }
}
