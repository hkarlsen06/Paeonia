import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

/// Alice calls and offers, Bob answers. All keys and content are synthetic.
struct CallSignalSealTests {
    private let callID = UUID()

    private static func sdp(fingerprint: String = "sha-256 AA:BB:CC", ufrag: String = "ufragA") -> String {
        "v=0\r\na=ice-ufrag:\(ufrag)\r\na=fingerprint:\(fingerprint)\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
    }

    private static func text(_ data: Data) throws -> String {
        try #require(String(bytes: data, encoding: .utf8))
    }

    private func signal(_ message: CallSignal.Message, version: Int = 1) -> CallSignal {
        CallSignal(callID: callID, devicesVersion: version, message: message)
    }

    private func seals(
        _ alice: PaeoniaEncryption, _ bob: PaeoniaEncryption
    ) -> (caller: CallSignalSeal, callee: CallSignalSeal) {
        (
            CallSignalSeal(callID: callID, role: .offerer, encryption: alice),
            CallSignalSeal(callID: callID, role: .answerer, encryption: bob)
        )
    }

    @Test func aSignalQueuedBeforeRotationIsNotAdmittedForTheNextKeys() throws {
        let pair = EncryptionFixture.Pair()
        let alice = PaeoniaEncryption.inMemory()
        let bob = PaeoniaEncryption.inMemory()
        alice.install(pair.session(for: pair.alice))
        bob.install(pair.session(for: pair.bob))
        var (caller, callee) = seals(alice, bob)
        let offer = try caller.seal(signal(.offer(sdp: Self.sdp(), number: 2)))
        let queued = try callee.verifier.verify(offer)
        let epoch = UUID()
        let member = pair.bob
        bob.install(EncryptionSession(
            identity: .init(userID: member.id, deviceID: member.device, coupleID: pair.couple,
                            partnerID: pair.alice.id, epochID: epoch),
            archiveID: member.archive, archiveKey: member.key, signingKey: member.signing,
            archives: [member.archive: member.key],
            epochs: [pair.epoch: pair.shared, epoch: SymmetricKey(size: .bits256)],
            signers: [member.device: member.signer, pair.alice.device: pair.alice.signer]
        ))
        #expect(throws: ContentProtectionError.revoked) { try callee.verifier.verify(offer) }
        #expect(throws: ContentProtectionError.revoked) { try callee.admit(queued) }
    }

    @Test func aRetiredSignerCanAuthenticateHistoryButNeverALiveCall() throws {
        let pair = EncryptionFixture.Pair()
        let alice = PaeoniaEncryption.inMemory()
        let bob = PaeoniaEncryption.inMemory()
        alice.install(pair.session(for: pair.alice))
        bob.install(pair.session(for: pair.bob))
        var (caller, callee) = seals(alice, bob)
        let offer = try caller.seal(signal(.offer(sdp: Self.sdp(), number: 1)))
        let before = try callee.verifier.verify(offer)
        let note = ContentBinding("note", object: pair.alice.id.encryptionID, revision: UUID().encryptionID)
        let historical = try alice.sealText("Earlier", for: note)
        var signer = pair.alice.signer
        signer.retired = true
        let member = pair.bob
        bob.install(EncryptionSession(
            identity: try bob.requireIdentity(), archiveID: member.archive,
            archiveKey: member.key, signingKey: member.signing,
            archives: [member.archive: member.key], epochs: [pair.epoch: pair.shared],
            signers: [member.device: member.signer, pair.alice.device: signer]
        ))
        #expect(try bob.openText(historical, for: note, author: pair.alice.id) == "Earlier")
        #expect(throws: ContentProtectionError.revoked) { try callee.verifier.verify(offer) }
        #expect(throws: ContentProtectionError.revoked) { try callee.admit(before) }
    }

    @Test func theAnswerOpensOnlyForTheOfferItTakesAndTheWireHidesTheSetup() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        var (caller, callee) = seals(alice, bob)
        let offerSDP = Self.sdp(fingerprint: "sha-256 01:02:03", ufrag: "canaryufrag")
        let offer = try caller.seal(signal(.offer(sdp: offerSDP, number: 7)))
        let wire = try Self.text(offer)
        for secret in ["01:02:03", "canaryufrag", "offer", "offer_number", "devices_version"] {
            #expect(!wire.contains(secret))
        }
        let heard1 = try callee.open(offer)
        #expect(heard1.message == .offer(sdp: offerSDP, number: 7))

        let candidate = CallIceCandidate(sdp: "candidate:1 1 udp 1 192.0.2.7 5000 typ host ufrag canaryufrag",
                                         sdpMid: "0", sdpMLineIndex: 0)
        let sealedCandidate = try caller.seal(signal(.candidate(candidate)))
        #expect(try !Self.text(sealedCandidate).contains("192.0.2.7"))
        let heard2 = try callee.open(sealedCandidate)
        #expect(heard2.message == .candidate(candidate))

        #expect(throws: CallSignalSeal.Refusal.answersNoOffer) {
            try callee.seal(signal(.answer(sdp: Self.sdp(), number: 8), version: 2))
        }
        let answerSDP = Self.sdp(fingerprint: "sha-256 09:08")
        let answer = try callee.seal(signal(.answer(sdp: answerSDP, number: 7), version: 2))
        let heard3 = try caller.open(answer)
        #expect(heard3.message == .answer(sdp: answerSDP, number: 7))

        // The same caller's next start of the app sent no offer 7, so it takes no answer to it.
        var relaunched = CallSignalSeal(callID: callID, role: .offerer, encryption: alice)
        #expect(throws: CallSignalSeal.Refusal.answersNoOffer) { try relaunched.open(answer) }
    }

    @Test func refusesAReplayAnOlderMessageAndAReplacedSession() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        var (caller, callee) = seals(alice, bob)
        let first = try caller.seal(signal(.muted(true)))
        let second = try caller.seal(signal(.muted(false)))
        let heard4 = try callee.open(second)
        #expect(heard4.message == .muted(false))
        #expect(throws: CallSignalSeal.Refusal.replayed) { try callee.open(second) }
        #expect(throws: CallSignalSeal.Refusal.replayed) { try callee.open(first) }

        var relaunched = CallSignalSeal(callID: callID, role: .offerer, encryption: alice)
        let heard5 = try callee.open(relaunched.seal(signal(.heart, version: 2)))
        #expect(heard5.message == .heart)
        #expect(throws: CallSignalSeal.Refusal.replayed) { try callee.open(caller.seal(signal(.heart, version: 2))) }
    }

    @Test func dropsTheDeviceTheCallMovedAwayFrom() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        var (caller, callee) = seals(alice, bob)
        let early = try callee.seal(signal(.restart, version: 2))
        let heard6 = try caller.open(callee.seal(signal(.restart, version: 3)))
        #expect(heard6.message == .restart)
        #expect(throws: CallSignalSeal.Refusal.movedAway) { try caller.open(early) }
    }

    @Test func pinsTheAnsweringDeviceFollowsAHandoffAndStopsAtRevocation() throws {
        let devices = EncryptionFixture.twoDevices()
        var caller = CallSignalSeal(callID: callID, role: .offerer, encryption: devices.alice)
        var ringing = CallSignalSeal(callID: callID, role: .answerer, encryption: devices.bob)
        var answering = CallSignalSeal(callID: callID, role: .answerer, encryption: devices.bobOther)
        let offer = try caller.seal(signal(.offer(sdp: Self.sdp(), number: 4)))
        _ = try ringing.open(offer)
        _ = try answering.open(offer)

        let answerSDP = Self.sdp(fingerprint: "sha-256 0B")
        let heard7 = try caller.open(answering.seal(signal(.answer(sdp: answerSDP, number: 4), version: 2)))
        #expect(heard7.message == .answer(sdp: answerSDP, number: 4))
        let rival = try ringing.seal(signal(.answer(sdp: Self.sdp(fingerprint: "sha-256 0A"), number: 4), version: 2))
        #expect(throws: CallSignalSeal.Refusal.otherDevice) { try caller.open(rival) }

        // Bob moves the call back to his first phone, and the second one's late message is dropped.
        let late = try answering.seal(signal(.heart, version: 2))
        let heard8 = try caller.open(ringing.seal(signal(.restart, version: 3)))
        #expect(heard8.message == .restart)
        #expect(throws: CallSignalSeal.Refusal.movedAway) { try caller.open(late) }

        // Alice's phone no longer trusts Bob's second phone, which then can't take the call back.
        devices.revoke()
        #expect(throws: ContentProtectionError.unverified) {
            try caller.open(answering.seal(signal(.restart, version: 4)))
        }
        let heard9 = try caller.open(ringing.seal(signal(.heart, version: 3)))
        #expect(heard9.message == .heart)
    }

    @Test func refusesTheWrongCallRoleSenderTimeOrAnyChange() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let stranger = try EncryptionFixture.makePair().alice
        var (caller, callee) = seals(alice, bob)
        let restart = try callee.seal(signal(.restart, version: 2))

        var otherCall = CallSignalSeal(callID: UUID(), role: .offerer, encryption: alice)
        #expect(throws: CallSignalSeal.Refusal.notThisCall) { try otherCall.open(restart) }
        // The call id outside the seal moved onto another call.
        let moved = try Self.text(restart)
            .replacingOccurrences(of: callID.uuidString, with: otherCall.callID.uuidString)
        #expect(throws: (any Error).self) { try otherCall.open(Data(moved.utf8)) }

        var aliceAnswering = CallSignalSeal(callID: callID, role: .answerer, encryption: alice)
        #expect(throws: CallSignalSeal.Refusal.sameRole) { try aliceAnswering.open(restart) }
        var ownEcho = CallSignalSeal(callID: callID, role: .offerer, encryption: bob)
        #expect(throws: CallSignalSeal.Refusal.notThePartner) { try ownEcho.open(restart) }
        var strangers = CallSignalSeal(callID: callID, role: .answerer, encryption: stranger)
        #expect(throws: (any Error).self) { try callee.open(strangers.seal(signal(.heart))) }

        var late = CallSignalSeal(callID: callID, role: .offerer, encryption: alice) {
            Date().addingTimeInterval(CallSignalSeal.freshness + 60)
        }
        #expect(throws: CallSignalSeal.Refusal.outOfTime) { try late.open(restart) }

        let envelope = try JSONDecoder().decode(CallSealedEnvelope.self, from: restart)
        let parts = envelope.call.sealed.components(separatedBy: ".")
        for index in parts.indices {
            var changed = parts
            changed[index] = (changed[index].hasPrefix("A") ? "B" : "A") + changed[index].dropFirst()
            let tampered = try JSONEncoder().encode(
                CallSealedEnvelope(call: .init(callID: callID, sealed: changed.joined(separator: "."))))
            #expect(throws: (any Error).self) { try caller.open(tampered) }
        }
        let heard10 = try caller.open(restart)
        #expect(heard10.message == .restart)
    }

    @Test func plaintextAndLockedKeysCarryNothing() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        var (caller, callee) = seals(alice, bob)
        let plain = Data(#"{"call":{"call_id":"\#(callID)","devices_version":1,"type":"restart"}}"#.utf8)
        #expect(throws: (any Error).self) { try caller.open(plain) }
        #expect(throws: CallSignalSeal.Refusal.noFingerprint) {
            try caller.seal(signal(.offer(sdp: "v=0\r\na=ice-ufrag:x\r\n", number: 1)))
        }
        let heart = try caller.seal(signal(.heart))
        bob.lock()
        #expect(throws: (any Error).self) { try callee.open(heart) }
        alice.lock()
        #expect(throws: (any Error).self) { try caller.seal(signal(.heart)) }
    }

    @Test func messagesVerifiedTogetherOffTheMainActorAdmitInTheOrderTheyArrived() async throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        var (caller, callee) = seals(alice, bob)
        let sent: [CallSignal.Message] = [.offer(sdp: Self.sdp(), number: 1), .muted(true), .muted(false)]
        let messages = try sent.map { try caller.seal(signal($0)) }
        let verifier = callee.verifier
        // Verifying keeps no state, so the messages verify at once and finish in any order.
        let opened = try await withThrowingTaskGroup(of: (Int, CallSignalSeal.Opened).self) { group in
            for (index, data) in messages.enumerated().reversed() {
                group.addTask { (index, try verifier.verify(data)) }
            }
            var opened: [Int: CallSignalSeal.Opened] = [:]
            for try await (index, message) in group { opened[index] = message }
            return opened
        }
        let heard = try messages.indices.map { try callee.admit(#require(opened[$0])).message }
        #expect(heard == sent)
        // A replay verifies again, and admitting it is refused.
        #expect(throws: CallSignalSeal.Refusal.replayed) { try callee.admit(verifier.verify(messages[1])) }
    }
}
