import Testing
@testable import PaeoniaApp

struct CallTurnsTests {
    /// Two phones in one call. Each hands its turn to the other, as the `screen` relay message does.
    private struct Call {
        var caller = CallTurns()
        var called = CallTurns()

        mutating func callerTells() {
            called.partnerChanged(to: caller.own)
        }

        mutating func calledTells() {
            caller.partnerChanged(to: called.own)
        }

        var callerGivesWay: Bool {
            caller.ownGivesWay(isCaller: true)
        }

        var calledGivesWay: Bool {
            called.ownGivesWay(isCaller: false)
        }
    }

    @Test func aShareStartedWhileThePartnerSharesTakesOver() {
        var call = Call()
        call.caller.startOwn()
        call.callerTells()

        call.called.startOwn()
        call.calledTells()
        #expect(call.callerGivesWay)
        #expect(!call.calledGivesWay)

        call.caller.stopOwn()
        call.callerTells()
        #expect(!call.calledGivesWay)

        // The caller takes it back the same way.
        call.caller.startOwn()
        call.callerTells()
        #expect(call.calledGivesWay)
        #expect(!call.callerGivesWay)
    }

    @Test func sharesStartedBeforeEitherHeardTheOtherLeaveTheCallersShare() {
        var call = Call()
        call.caller.startOwn()
        call.called.startOwn()
        call.callerTells()
        call.calledTells()
        #expect(!call.callerGivesWay)
        #expect(call.calledGivesWay)
    }

    @Test func aShareThatWasStartingWhenThePartnerStartedTakesOverOnceItRuns() {
        var call = Call()
        call.caller.startOwn()
        call.callerTells()
        // The called phone's share is still starting, so it has no turn and keeps going.
        #expect(!call.calledGivesWay)

        call.called.startOwn()
        call.calledTells()
        #expect(call.callerGivesWay)
        #expect(!call.calledGivesWay)
    }

    @Test func aPhoneThatRunsWhatItRanBeforeIsNotAChange() {
        var turns = CallTurns()
        var changes = [turns.ownRuns(false)]
        changes.append(turns.ownRuns(true))
        changes.append(turns.ownRuns(true))
        #expect(turns.own == 1)
        changes.append(turns.ownRuns(false))
        #expect(turns.own == nil)
        #expect(changes == [false, true, false, true])
    }
}

/// Two phones that each send both cameras when their person flips to them, and tell the other with the
/// `both` message (`CallSignal.Message.bothCameras`), as `CallMediaSession` does. A message crosses when
/// the test says so, so every order of arrival can be tried.
struct CallBothCamerasTakeoverTests {
    private struct Phone {
        var turns = CallTurns()
        var choice = CallCameraChoice(isOn: true)
        let isCaller: Bool
        var sent: [Int?] = []
        /// Heat, a share or sleep mode holds both cameras back (`CallBothCamerasBlock`).
        var isBlocked = false

        var sendsBoth: Bool { choice.mode.isBoth && !isBlocked }

        mutating func setBlocked(_ isBlocked: Bool) {
            self.isBlocked = isBlocked
            claim()
        }

        mutating func flip() {
            choice.flip()
            claim()
        }

        mutating func hear(_ turn: Int?) {
            turns.partnerChanged(to: turn)
            if turns.partnerTakesOver(isCaller: isCaller) {
                choice.giveUpBoth()
                claim()
            }
        }

        private mutating func claim() {
            if turns.ownRuns(sendsBoth) { sent.append(turns.own) }
        }
    }

    private struct Call {
        var caller = Phone(isCaller: true)
        var called = Phone(isCaller: false)

        /// Hands each phone the messages the other has sent so far.
        mutating func deliver(callerFirst: Bool = true) {
            let toCalled = caller.sent, toCaller = called.sent
            caller.sent = []
            called.sent = []
            if callerFirst {
                toCalled.forEach { called.hear($0) }
                toCaller.forEach { caller.hear($0) }
            } else {
                toCaller.forEach { caller.hear($0) }
                toCalled.forEach { called.hear($0) }
            }
        }

        var senders: Int { [caller, called].filter(\.sendsBoth).count }
    }

    @Test func theLaterFlipToBothTakesOverAndTheFirstGoesBackToItsFrontCamera() {
        var call = Call()
        call.caller.flip()
        call.deliver()
        #expect(call.senders == 1)

        call.called.flip()
        #expect(call.senders == 2)
        call.deliver()
        #expect(call.caller.choice.mode == .single(.front))
        #expect(call.called.sendsBoth)
        #expect(call.senders == 1)
    }

    @Test func theOneThatWasTakenOverDoesNotComeBackWhenThePartnerStops() {
        var call = Call()
        call.caller.flip()
        call.deliver()
        call.called.flip()
        call.deliver()

        call.called.flip()
        call.deliver()
        #expect(call.senders == 0)
        #expect(call.caller.choice.mode == .single(.front))
    }

    @Test(arguments: [true, false])
    func flipsThatCrossOnTheWireLeaveTheCallersAlone(callerHearsFirst: Bool) {
        var call = Call()
        call.caller.flip()
        call.called.flip()
        #expect(call.senders == 2)

        call.deliver(callerFirst: callerHearsFirst)
        #expect(call.caller.sendsBoth)
        #expect(!call.called.sendsBoth)
        call.deliver(callerFirst: callerHearsFirst)
        #expect(call.senders == 1)
    }

    @Test func aTakenOverPhoneThatFlipsToBothAgainTakesItBack() {
        var call = Call()
        call.caller.flip()
        call.deliver()
        call.called.flip()
        call.deliver()
        call.deliver()

        call.caller.flip()
        call.deliver()
        call.deliver()
        #expect(call.caller.sendsBoth)
        #expect(call.called.choice.mode == .single(.front))
    }

    @Test func aPhoneHeldBackByHeatGivesWayAndDoesNotTakeOverWhenItCools() {
        var call = Call()
        call.caller.flip()
        call.deliver()
        call.caller.setBlocked(true)
        call.deliver()

        call.called.flip()
        call.deliver()
        call.caller.setBlocked(false)
        call.deliver()
        #expect(call.caller.choice.mode == .single(.front))
        #expect(call.called.sendsBoth)
        #expect(call.senders == 1)
    }

    @Test func aPartnerThatSendsOneCameraChangesNothing() {
        var call = Call()
        call.caller.flip()
        call.deliver()
        #expect(call.caller.sendsBoth)
        #expect(call.called.choice.mode == .single(.front))
        #expect(call.called.turns.partners == 1)
    }
}

