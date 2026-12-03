import Foundation
import Testing
@testable import PaeoniaApp

struct CallSleepTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// Two phones in one call. Each hands its mode to the other, as the `sleep` relay message does.
    private struct Call {
        var caller = CallSleep()
        var called = CallSleep()

        @discardableResult mutating func callerTells() -> Bool {
            called.receive(caller.mode, isCaller: false)
        }

        @discardableResult mutating func calledTells() -> Bool {
            caller.receive(called.mode, isCaller: true)
        }
    }

    @Test func eitherPhoneTurnsSleepModeOnAndOffForBoth() {
        var call = Call()
        call.called.set(isOn: true, endsAt: nil)
        #expect(call.calledTells() == true)
        #expect(call.caller.isOn)

        call.caller.set(isOn: false, endsAt: nil)
        #expect(call.callerTells() == true)
        #expect(!call.called.isOn)
    }

    @Test func changesMadeBeforeEitherHeardTheOtherLeaveTheCallers() {
        var call = Call()
        call.caller.set(isOn: true, endsAt: nil)
        call.called.set(isOn: true, endsAt: start + 1_800)
        #expect(call.calledTells() == false)
        #expect(call.callerTells() == true)
        #expect(call.caller.mode == call.called.mode)
        #expect(call.called.endsAt == nil)
    }

    @Test func aModeSaidAgainChangesNothing() {
        var call = Call()
        call.caller.set(isOn: true, endsAt: start + 3_600)
        call.callerTells()
        // The relay reconnects, and both phones say their mode again.
        #expect(call.callerTells() == false)
        #expect(call.calledTells() == false)
        #expect(call.called.endsAt == start + 3_600)
    }

    @Test func eachPhoneEndsTheCallOnItsOwnClock() throws {
        // The caller's clock is 10 minutes behind the called phone's, and the message takes 2 seconds.
        let callerNow = start
        let calledNow = start + 600
        var caller = CallSleep()
        var called = CallSleep()
        caller.set(isOn: true, endsAt: callerNow + 1_800)

        let sent = CallSleepWire(caller.mode, at: callerNow)
        #expect(sent.secondsLeft == 1_800)
        #expect(called.receive(sent.mode(receivedAt: calledNow + 2), isCaller: false) == true)
        #expect(called.endsAt == calledNow + 1_802)

        // Ten minutes later the relay reconnects and the caller says its mode again.
        let again = CallSleepWire(caller.mode, at: callerNow + 600)
        #expect(again.secondsLeft == 1_200)
        #expect(called.receive(again.mode(receivedAt: calledNow + 603), isCaller: false) == false)
        #expect(called.endsAt == calledNow + 1_802)

        // A timer that ran out as it was said again arms nothing on the phone that hears it.
        let late = CallSleepWire(caller.mode, at: callerNow + 2_000)
        #expect(late.secondsLeft == 0)
    }

    @Test func aPhoneThatComesBackTakesTheModeTheCallHas() {
        var call = Call()
        call.called.set(isOn: true, endsAt: nil)
        call.calledTells()
        // iOS closed the caller's app, and it rejoined with nothing.
        call.caller = CallSleep()
        #expect(call.callerTells() == false)
        #expect(call.calledTells() == true)
        #expect(call.caller.isOn)
    }

    @Test func wakingUpOnOnePhoneLeavesThePartnerAsleep() {
        var call = Call()
        let turnedOn = call.caller.choose(isOn: true)
        #expect(turnedOn)
        call.callerTells()

        call.called.wakeUpHere()
        #expect(!call.called.isAsleepHere)
        #expect(call.called.isOn)
        // Waking up says nothing to the partner's phone.
        #expect(call.calledTells() == false)
        #expect(call.caller.isAsleepHere)

        // A new timer from the partner keeps this phone awake, and going back to sleep tells nobody.
        call.caller.set(isOn: true, endsAt: start + 1_800)
        call.callerTells()
        #expect(!call.called.isAsleepHere)
        let wentBackToSleep = call.called.choose(isOn: true)
        #expect(!wentBackToSleep)
        #expect(call.called.isAsleepHere)

        // Turning it off for both, then on again, puts both phones to sleep.
        call.called.wakeUpHere()
        let turnedOff = call.called.choose(isOn: false)
        #expect(turnedOff)
        call.calledTells()
        #expect(!call.caller.isOn)
        let turnedOnAgain = call.caller.choose(isOn: true)
        #expect(turnedOnAgain)
        call.callerTells()
        #expect(call.called.isAsleepHere)
    }

    @Test func thePartnersRestCountsOnlyWhileFreshAndNewest() {
        var sleep = CallSleep()
        #expect(sleep.receiveRest(.resting, counter: 1) == false)

        sleep.set(isOn: true, endsAt: nil)
        #expect(sleep.receiveRest(.awake, counter: 2) == true)
        #expect(sleep.receiveRest(.resting, counter: 3) == true)
        // An older message that arrives late.
        #expect(sleep.receiveRest(.awake, counter: 2) == false)
        #expect(sleep.partnerRest == .resting)

        #expect(sleep.partnerWentAway() == true)
        #expect(sleep.partnerRest == .unknown)
        // The phone that came back counts from the start again.
        #expect(sleep.receiveRest(.resting, counter: 1) == true)

        sleep.set(isOn: false, endsAt: nil)
        #expect(sleep.partnerRest == .unknown)
    }

    @Test func ownRestCountsUpWithEachChangeAndIsForgottenWhenSleepModeTurnsOff() {
        var sleep = CallSleep()
        sleep.set(isOn: true, endsAt: nil)
        #expect(sleep.setRest(.awake) == true)
        #expect(sleep.setRest(.awake) == false)
        #expect(sleep.setRest(.resting) == true)
        #expect(sleep.restCounter == 2)

        var mode = sleep.mode
        mode.isOn = false
        mode.version += 1
        #expect(sleep.receive(mode, isCaller: true) == true)
        #expect(sleep.rest == .unknown)
        #expect(sleep.restCounter == 3)
    }

    @Test func sleepRestAndMuteMessagesSurviveTheRelay() throws {
        let callID = UUID()
        let messages: [CallSignal.Message] = [
            .sleep(try #require(CallSleepWire(isOn: true, secondsLeft: 1_800, version: 3))),
            .sleep(try #require(CallSleepWire(isOn: true, secondsLeft: nil, version: 4))),
            .sleep(try #require(CallSleepWire(isOn: false, secondsLeft: nil, version: 5))),
            .rest(.resting, counter: 7),
            .rest(.unknown, counter: 8),
            .muted(true),
            .muted(false),
        ]
        for message in messages {
            let data = try JSONEncoder().encode(CallSignal(callID: callID, devicesVersion: 2, message: message))
            #expect(try JSONDecoder().decode(CallSignal.self, from: data).message == message)
        }
        let unknownRest = Data(
            #"{"call_id":"\#(callID)","devices_version":2,"type":"rest","rest":"dreaming","counter":1}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(CallSignal.self, from: unknownRest) }

        // A version that would overflow when this phone changes the mode next, or a time beyond the
        // longest timer, is refused.
        for fields in [
            #""on":true,"version":\#(Int.max)"#,
            #""on":true,"version":-1"#,
            #""on":true,"ends_in":-5,"version":2"#,
            #""on":true,"ends_in":\#(CallSleepWire.maxSecondsLeft + 1),"version":2"#,
        ] {
            let data = Data(#"{"call_id":"\#(callID)","devices_version":2,"type":"sleep",\#(fields)}"#.utf8)
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(CallSignal.self, from: data) }
        }
    }
}

struct CallTogetherSignalTests {
    @Test func togetherMessagesSurviveTheRelayAndALongTopicKeyIsRefused() throws {
        let callID = UUID()
        let questionID = UUID()
        let messages: [CallSignal.Message] = [
            .together(.question, turn: nil),
            .together(.topic(key: "travel_and_places"), turn: nil),
            .together(.round(TopicRound(topicKey: "travel_and_places", questionID: questionID)), turn: 3),
            .together(.memory(id: UUID()), turn: nil),
            .together(.drawing, turn: nil),
            .together(.games, turn: nil),
        ]
        for message in messages {
            let data = try JSONEncoder().encode(CallSignal(callID: callID, devicesVersion: 2, message: message))
            #expect(try JSONDecoder().decode(CallSignal.self, from: data).message == message)
        }

        func round(_ fields: String) -> Data {
            Data(#"{"call_id":"\#(callID)","devices_version":2,"type":"together","what":"round",\#(fields)}"#.utf8)
        }
        let wire = round(#""topic":"travel_and_places","question_id":"\#(questionID)""#)
        #expect(try JSONDecoder().decode(CallSignal.self, from: wire).message
            == .together(.round(TopicRound(topicKey: "travel_and_places", questionID: questionID)), turn: nil))

        let tooLong = String(repeating: "a", count: CallTogether.maxTopicKeyLength + 1)
        for fields in [
            #""topic":"\#(tooLong)","question_id":"\#(questionID)""#,
            #""topic":"","question_id":"\#(questionID)""#,
            #""topic":"travel_and_places""#,
        ] {
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(CallSignal.self, from: round(fields)) }
        }
    }
}

struct CallShownSignalTests {
    @Test func shownSizesSurviveTheRelayAndAnUnknownSizeIsRefused() throws {
        let callID = UUID()
        for size in [CallShownSize.large, .small] {
            let data = try JSONEncoder().encode(CallSignal(callID: callID, devicesVersion: 2, message: .shown(size)))
            #expect(try JSONDecoder().decode(CallSignal.self, from: data).message == .shown(size))
        }
        for fields in [#","size":"huge""#, ""] {
            let data = Data(#"{"call_id":"\#(callID)","devices_version":2,"type":"shown"\#(fields)}"#.utf8)
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(CallSignal.self, from: data) }
        }
    }
}

struct CallQuietTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let quietLevel = CallQuiet.loudLevel - 20
    private let loudLevel = CallQuiet.loudLevel + 20

    /// A sample every 2 seconds from `from` up to `to`, in seconds after the start.
    private func listen(_ quiet: inout CallQuiet, level: Double, from: TimeInterval, to: TimeInterval) {
        for second in stride(from: from, to: to, by: 2) {
            quiet.note(level: level, at: start + second)
        }
    }

    @Test func aPluggedInPhoneRestsAfterHalfAnHourOfQuiet() {
        var quiet = CallQuiet()
        #expect(quiet.rest(isPluggedIn: true, at: start) == .unknown)

        listen(&quiet, level: quietLevel, from: 0, to: CallQuiet.restAfter)
        #expect(quiet.rest(isPluggedIn: true, at: start + CallQuiet.restAfter - 1) == .awake)
        #expect(quiet.rest(isPluggedIn: true, at: start + CallQuiet.restAfter) == .resting)
        #expect(quiet.rest(isPluggedIn: false, at: start + CallQuiet.restAfter) == .awake)
    }

    @Test func oneLoudSampleIsNotSoundButTwoWithinAMinuteAre() {
        var quiet = CallQuiet()
        listen(&quiet, level: quietLevel, from: 0, to: 600)
        // A cough.
        quiet.note(level: loudLevel, at: start + 600)
        listen(&quiet, level: quietLevel, from: 602, to: CallQuiet.restAfter)
        #expect(quiet.rest(isPluggedIn: true, at: start + CallQuiet.restAfter) == .resting)

        // Two loud samples 30 seconds apart start the quiet time over.
        quiet.note(level: loudLevel, at: start + 2_000)
        quiet.note(level: loudLevel, at: start + 2_030)
        #expect(quiet.rest(isPluggedIn: true, at: start + 2_030 + CallQuiet.restAfter - 1) == .awake)
        #expect(quiet.rest(isPluggedIn: true, at: start + 2_030 + CallQuiet.restAfter) == .resting)
    }

    @Test func aPhoneThatCouldNotMeasureIsUnknownAndStartsOver() {
        var quiet = CallQuiet()
        listen(&quiet, level: quietLevel, from: 0, to: CallQuiet.restAfter)
        quiet.noteUnknown()
        #expect(quiet.rest(isPluggedIn: true, at: start + CallQuiet.restAfter) == .unknown)

        quiet.note(level: quietLevel, at: start + 2_000)
        #expect(quiet.rest(isPluggedIn: true, at: start + 2_000 + CallQuiet.restAfter - 1) == .awake)
        #expect(quiet.rest(isPluggedIn: true, at: start + 2_000 + CallQuiet.restAfter) == .resting)
    }
}
