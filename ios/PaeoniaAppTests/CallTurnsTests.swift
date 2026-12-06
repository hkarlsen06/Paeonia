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

/// Two phones that each send both cameras when their person flips to them and their plan
/// (`CallCameraPolicy`) lets them, and tell the other with the `both` message
/// (`CallSignal.Message.bothCameras`), as `CallMediaSession` does. A message crosses when the test says
/// so, so every order of arrival can be tried.
struct CallBothCamerasTakeoverTests {
    private struct Phone {
        var turns = CallTurns()
        var choice = CallCameraChoice(isOn: true)
        let isCaller: Bool
        var sent: [Int?] = []
        var conditions = CallCameraConditions(
            canRunBoth: true, isSharingScreen: false, isSleepModeOn: false, heat: .normal, shownByPartner: .large,
            shownHere: .large, partnerSendsBoth: false)

        var plan: CallCameraPlan { CallCameraPolicy.plan(choice, conditions) }
        var sendsBoth: Bool { plan.mode?.isBoth == true }

        /// Heat narrows a choice of both to the camera that runs, as `CallMediaSession` has the engine do.
        mutating func setHeat(_ heat: CallHeat) {
            conditions.heat = heat
            _ = choice.narrow(for: plan.bothBlock)
            claim()
        }

        mutating func setSharing(_ isSharing: Bool) {
            conditions.isSharingScreen = isSharing
            claim()
        }

        mutating func flip() {
            choice.flip(plan.bothBlock)
            claim()
        }

        mutating func toggleFrontCamera() {
            choice.toggleFrontCamera(plan.bothBlock)
            claim()
        }

        mutating func hear(_ turn: Int?) {
            if turns.partnerTakesOver(turn, isCaller: isCaller, canRun: plan.bothBlock != .unsupported) {
                choice.giveUpBoth()
                claim()
            }
        }

        /// Says its turn again, as a phone does each time the other rejoins the relay or answers.
        mutating func sayAgain() {
            sent.append(turns.own)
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

    @Test func theLaterFlipToBothTakesOverAndTheFirstKeepsItsMainCamera() {
        var call = Call()
        call.caller.flip()
        call.deliver()
        #expect(call.senders == 1)

        call.called.flip()
        #expect(call.senders == 2)
        call.deliver()
        #expect(call.caller.choice.mode == .single(.back))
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
        #expect(call.caller.choice.mode == .single(.back))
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

    /// The taken-over phone keeps its back camera alone, so the front-camera button is its one tap back to both.
    @Test func aTakenOverPhoneThatTurnsItsFrontCameraBackOnTakesItBack() {
        var call = Call()
        call.caller.flip()
        call.deliver()
        call.called.flip()
        call.deliver()
        call.deliver()
        #expect(call.caller.choice.mode == .single(.back))

        call.caller.toggleFrontCamera()
        call.deliver()
        call.deliver()
        #expect(call.caller.sendsBoth)
        #expect(call.called.choice.mode == .single(.back))
    }

    @Test func aPhoneHeldBackByHeatKeepsItsCameraAndDoesNotTakeOverWhenItCools() {
        var call = Call()
        call.caller.flip()
        call.deliver()
        call.caller.setHeat(.warm)
        call.deliver()

        call.called.flip()
        call.deliver()
        call.caller.setHeat(.normal)
        call.deliver()
        #expect(call.caller.choice.mode == .single(.back))
        #expect(call.called.sendsBoth)
        #expect(call.senders == 1)
    }

    @Test func aTurnSaidAgainDoesNotTakeOverAWishThatWaits() {
        var call = Call()
        call.called.flip()
        call.deliver()
        call.caller.setSharing(true)
        call.caller.flip()
        #expect(call.caller.plan.mode == .single(.back))

        call.called.sayAgain()
        call.deliver()
        #expect(call.caller.choice.mode == .bothCameras)
        #expect(call.caller.plan.mode == .single(.back))
    }

    @Test func aPhoneThatCantRunBothKeepsItsBackCameraWhenThePartnerStartsBoth() {
        var call = Call()
        call.caller.conditions.canRunBoth = false
        call.caller.flip()
        call.called.flip()
        call.deliver()
        #expect(call.caller.plan.mode == .single(.back))
        #expect(call.called.sendsBoth)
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

struct CallRoundTurnsTests {
    @Test func twoMovesAtOnceEndOnTheCallersQuestion() {
        var caller = CallRoundTurns()
        var called = CallRoundTurns()
        let callersMove = caller.next()
        let calledsMove = called.next()
        let callerFollows = caller.follows(calledsMove, isCaller: true)
        let calledFollows = called.follows(callersMove, isCaller: false)
        #expect(!callerFollows)
        #expect(calledFollows)
    }

    @Test func aMoveAfterHearingThePartnersWins() {
        var caller = CallRoundTurns()
        var called = CallRoundTurns()
        let calledFollows = called.follows(caller.next(), isCaller: false)
        let callerFollows = caller.follows(called.next(), isCaller: true)
        #expect(calledFollows)
        #expect(callerFollows)
    }

    @Test func bothPhonesEndOnTheSameQuestionWhenOneMovesTwiceMeanwhile() {
        var caller = CallRoundTurns()
        var called = CallRoundTurns()
        let callersMove = caller.next()
        let calledsFirst = called.next()
        let calledsSecond = called.next()
        let callerFollowsFirst = caller.follows(calledsFirst, isCaller: true)
        let callerFollowsSecond = caller.follows(calledsSecond, isCaller: true)
        let calledFollows = called.follows(callersMove, isCaller: false)
        #expect(!callerFollowsFirst)
        #expect(callerFollowsSecond)
        #expect(!calledFollows)
    }
}
