import Foundation
import SwiftUI
import Testing
@testable import PaeoniaApp

/// The quiet screen on the real `CallEngine`. The offer comes after a moment instead of two minutes, and a test only
/// counts on it not coming sooner, so a busy Mac never fails it.
@MainActor
@Suite(.serialized)
struct CallQuietEngineTests {
    // MARK: The microphone is the person's own

    /// Only a tap on Mute or the system's own controls turns a microphone on or off, so the quiet screen may come and
    /// go without a word to the system about it.
    @Test(arguments: [false, true])
    func theQuietScreenLeavesTheMicrophoneAsItIs(isMuted: Bool) async throws {
        let phone = CallQuietPhone(isMuted: isMuted)
        phone.engine.setQuietScreen(true)
        #expect(phone.session.showsQuiet)
        #expect(phone.session.isMuted == isMuted)
        phone.engine.setQuietScreen(false)
        #expect(!phone.session.quiet.isOn)
        #expect(phone.session.isMuted == isMuted)
        try await expectOnlyTheirOwnTap(on: phone)
    }

    /// The system hears of a request a moment later, so the person's own tap on Mute goes last, and must be the only
    /// one.
    private func expectOnlyTheirOwnTap(
        on phone: CallQuietPhone, at location: SourceLocation = #_sourceLocation
    ) async throws {
        let wasMuted = phone.session.isMuted
        phone.engine.setMuted(!wasMuted)
        try await phone.wait(at: location) { phone.session.isMuted != wasMuted }
        #expect(phone.system.asks == [!wasMuted], sourceLocation: location)
    }

    /// What keeps a call from going quiet, and brings the ordinary screen back.
    enum Reason: CaseIterable { case ownCamera, partnersCamera, ownShare, partnersShare, sleep, partnersSleep }

    private func bring(_ reason: Reason, to phone: CallQuietPhone) {
        switch reason {
        case .ownCamera:
            phone.session.camera.isOn = true
            phone.engine.followQuiet(in: phone.run)
        case .partnersCamera: phone.engine.partnerCamerasChanged(.oneCamera(.on), in: phone.run)
        case .ownShare: phone.engine.screenShareChanged(.on, notice: nil, in: phone.run)
        case .partnersShare: phone.engine.partnerScreenChanged(true, sideways: CallShareSideways(), in: phone.run)
        case .sleep: phone.engine.setSleepMode(true)
        case .partnersSleep: phone.engine.partnerSleepHeard(CallSleepMode(isOn: true, version: 1), in: phone.run)
        }
    }

    @Test(arguments: Reason.allCases, [false, true])
    func aPictureOrSleepModeEndsItAndLeavesTheMicrophoneAsItIs(_ reason: Reason, isMuted: Bool) async throws {
        let phone = CallQuietPhone(isMuted: isMuted)
        phone.engine.setQuietScreen(true)
        bring(reason, to: phone)
        #expect(!phone.session.quiet.isOn)
        phone.engine.setQuietScreen(true)
        #expect(!phone.session.quiet.isOn)
        #expect(phone.session.isMuted == isMuted)
        try await expectOnlyTheirOwnTap(on: phone)
    }

    /// The wide button's words and light go by the microphone and the sound, whoever turned it on or off.
    @Test func theButtonSaysThatThePartnerHearsOnlyWhenTheyCan() async throws {
        let phone = CallQuietPhone()
        phone.engine.setQuietScreen(true)
        #expect(phone.session.quietMicrophone == .off)
        phone.engine.setMuted(false)
        try await phone.wait { phone.session.quietMicrophone == .heard }

        let active = phone.session.phase
        phone.session.phase = .reconnecting(since: .now)
        #expect(phone.session.quietMicrophone == .onUnheard)
        phone.session.phase = active
        // Another call or an alarm has the phone's sound.
        phone.session.hasAudio = false
        #expect(phone.session.quietMicrophone == .onUnheard)
        phone.session.hasAudio = true

        phone.system.turnsMicrophone(on: false)
        #expect(phone.session.quietMicrophone == .off)
        phone.system.turnsMicrophone(on: true)
        #expect(phone.session.quietMicrophone == .heard)
    }

    // MARK: The offer

    @Test func aQuietCallOffersItOnce() async throws {
        let phone = CallQuietPhone()
        phone.engine.followQuiet(in: phone.run)
        try await phone.wait { phone.session.quiet.isOffered }
        // They say something without closing it, and both go quiet again.
        phone.engine.setMuted(false)
        try await phone.wait { !phone.session.isMuted }
        #expect(!phone.session.quiet.isOffered)
        phone.engine.setMuted(true)
        try await phone.wait { phone.session.isMuted }
        try await Task.sleep(for: phone.engine.quietOfferDelay * 2)
        #expect(!phone.session.quiet.isOffered)
    }

    @Test func aPersonWhoUsedItGetsNoOffer() async throws {
        let phone = CallQuietPhone()
        phone.engine.setQuietScreen(true)
        phone.engine.setQuietScreen(false)
        try await Task.sleep(for: phone.engine.quietOfferDelay * 2)
        #expect(!phone.session.quiet.isOffered)
    }

    @Test(arguments: Reason.allCases)
    func theOfferNeverShowsBesideSomethingToSee(_ reason: Reason) async throws {
        let shown = CallQuietPhone(), early = CallQuietPhone()
        shown.engine.followQuiet(in: shown.run)
        try await shown.wait { shown.session.quiet.isOffered }
        early.engine.followQuiet(in: early.run)
        for phone in [shown, early] {
            bring(reason, to: phone)
            #expect(!phone.session.quiet.isOffered)
        }
        try await Task.sleep(for: early.engine.quietOfferDelay * 2)
        #expect(!early.session.quiet.isOffered)
    }
}
