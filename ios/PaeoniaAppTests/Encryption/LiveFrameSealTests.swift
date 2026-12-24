import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// Alice draws, plays and moves in the app; Bob's phone takes it. All keys and content are synthetic.
struct LiveFrameSealTests {
    private static let canary = #"{"type":"live","id":"stroke-canary","points":[[12.5,40.25,0,0,1.57]]}"#

    private struct Phones {
        let pair = EncryptionFixture.Pair()
        let alice: PaeoniaEncryption
        let bob: PaeoniaEncryption

        init() {
            alice = PaeoniaEncryption(retries: ContentRetryStore(directory: Self.directory()))
            bob = PaeoniaEncryption(retries: ContentRetryStore(directory: Self.directory()))
            alice.install(pair.session(for: pair.alice))
            bob.install(pair.session(for: pair.bob))
        }

        static func directory() -> URL {
            URL.temporaryDirectory.appending(path: UUID().uuidString)
        }

        /// `member`'s keys after the couple moved to `epoch`, or without the partner's device when it was revoked.
        func session(
            for member: EncryptionFixture.Member, epoch: UUID, key: SymmetricKey, partnerRevoked: Bool = false
        ) -> EncryptionSession {
            let partner = member.id == pair.alice.id ? pair.bob : pair.alice
            var signers = [member.device: member.signer]
            if !partnerRevoked { signers[partner.device] = partner.signer }
            return EncryptionSession(
                identity: EncryptionIdentity(
                    userID: member.id, deviceID: member.device, coupleID: pair.couple, partnerID: partner.id,
                    epochID: epoch
                ),
                archiveID: member.archive, archiveKey: member.key, signingKey: member.signing,
                archives: [member.archive: member.key], epochs: [pair.epoch: pair.shared].merging([epoch: key]) { $1 },
                signers: signers
            )
        }
    }

    private func take(_ receiver: inout LiveFrameSeal, _ text: String, encryption: PaeoniaEncryption) throws -> String {
        try receiver.admit(LiveFrameSeal.open(text, room: receiver.room, encryption: encryption))
    }

    @Test func aFrameOpensOnlyOnThePartnersPhoneAndTheWireHidesIt() throws {
        let phones = Phones()
        var sender = LiveFrameSeal(room: .canvas, encryption: phones.alice)
        var receiver = LiveFrameSeal(room: .canvas, encryption: phones.bob)
        let sealed = try sender.seal(Self.canary)
        // A single decimal such as 12.5 can span two UUIDs separated by a dot.
        // Check the coordinate pair, including in decoded binary fields.
        let packet = try ContentCipher(sealed)
        let fields = [packet.ownerWrap, packet.sharedWrap, packet.payload, packet.signature].compactMap { $0 }
        for secret in ["stroke-canary", "points", "12.5,40.25"] {
            #expect(Self.canary.contains(secret))
            #expect(!sealed.contains(secret))
            #expect(fields.allSatisfy { !$0.contains(Data(secret.utf8)) })
        }
        #expect(sealed.hasPrefix("p1.s."))
        #expect(try take(&receiver, sealed, encryption: phones.bob) == Self.canary)

        // Alice's own phone never takes her frame back, and a stranger's phone cannot open it.
        var own = LiveFrameSeal(room: .canvas, encryption: phones.alice)
        #expect(throws: LiveFrameSeal.Refusal.notThePartner) { try take(&own, sealed, encryption: phones.alice) }
        let stranger = try EncryptionFixture.makePair().bob
        var strangers = LiveFrameSeal(room: .canvas, encryption: stranger)
        #expect(throws: (any Error).self) { try take(&strangers, sealed, encryption: stranger) }
    }

    @Test func aReplayedOrReorderedFrameIsRefused() throws {
        let phones = Phones()
        var sender = LiveFrameSeal(room: .presence, encryption: phones.alice)
        var receiver = LiveFrameSeal(room: .presence, encryption: phones.bob)
        let first = try sender.seal(#"{"presence":{"from":"a","here":true}}"#)
        let second = try sender.seal(#"{"presence":{"from":"a","here":false}}"#)
        _ = try take(&receiver, second, encryption: phones.bob)
        #expect(throws: LiveFrameSeal.Refusal.replayed) { try take(&receiver, first, encryption: phones.bob) }
        #expect(throws: LiveFrameSeal.Refusal.replayed) { try take(&receiver, second, encryption: phones.bob) }
        // A refused frame changes nothing, so the next one passes.
        let third = try sender.seal(#"{"presence":{"from":"a","here":true}}"#)
        #expect(try take(&receiver, third, encryption: phones.bob).contains("true"))
    }

    @Test func twoOfThePartnersConnectionsInOneRoomBothPass() throws {
        let phones = Phones()
        // The Us tab and the canvas each keep a connection to the canvas room.
        var usTab = LiveFrameSeal(room: .canvas, encryption: phones.alice)
        var canvas = LiveFrameSeal(room: .canvas, encryption: phones.alice)
        var receiver = LiveFrameSeal(room: .canvas, encryption: phones.bob)
        for _ in 0..<3 {
            _ = try take(&receiver, usTab.seal(#"{"type":"hello"}"#), encryption: phones.bob)
            _ = try take(&receiver, canvas.seal(#"{"type":"ops"}"#), encryption: phones.bob)
        }
        // A new screen after a relaunch is a new session, and passes too.
        var relaunched = LiveFrameSeal(room: .canvas, encryption: phones.alice)
        _ = try take(&receiver, relaunched.seal(#"{"type":"hello"}"#), encryption: phones.bob)
    }

    @Test func aFrameForAnotherRoomIsRefused() throws {
        let phones = Phones()
        var game = LiveFrameSeal(room: .game(.drawAndGuess), encryption: phones.alice)
        let move = try game.seal(#"{"game":"draw_and_guess","message":{"word":"canary"}}"#)
        for room in [LiveRelayRoom.canvas, .presence, .game(.mindMeld)] {
            var receiver = LiveFrameSeal(room: room, encryption: phones.bob)
            #expect(throws: LiveFrameSeal.Refusal.notThisRoom) { try take(&receiver, move, encryption: phones.bob) }
        }
        var right = LiveFrameSeal(room: .game(.drawAndGuess), encryption: phones.bob)
        #expect(try take(&right, move, encryption: phones.bob).contains("canary"))
    }

    @Test func afterARotationOnlyFramesOfTheNewEpochPass() throws {
        let phones = Phones()
        var oldSender = LiveFrameSeal(room: .canvas, encryption: phones.alice)
        let beforeRotation = try oldSender.seal(Self.canary)
        let queued = try LiveFrameSeal.open(beforeRotation, room: .canvas, encryption: phones.bob)

        let epoch = UUID()
        let key = SymmetricKey(size: .bits256)
        phones.bob.install(phones.session(for: phones.pair.bob, epoch: epoch, key: key))
        var receiver = LiveFrameSeal(room: .canvas, encryption: phones.bob)
        // Bob still holds the old epoch's key, for history, but a live frame of it is late or replayed.
        #expect(throws: ContentProtectionError.revoked) { try receiver.admit(queued) }
        #expect(throws: LiveFrameSeal.Refusal.staleEpoch) {
            try take(&receiver, beforeRotation, encryption: phones.bob)
        }

        phones.alice.install(phones.session(for: phones.pair.alice, epoch: epoch, key: key))
        let afterRotation = try oldSender.seal(Self.canary)
        #expect(try phones.alice.inspect(afterRotation).epoch == epoch)
        #expect(try take(&receiver, afterRotation, encryption: phones.bob) == Self.canary)
    }

    @Test func aRevokedDeviceOrATamperedFrameIsRefused() throws {
        let phones = Phones()
        var sender = LiveFrameSeal(room: .canvas, encryption: phones.alice)
        let sealed = try sender.seal(Self.canary)

        var tampered = Array(sealed)
        let body = sealed.split(separator: ".")[0..<12].joined(separator: ".").count + 5
        tampered[body] = tampered[body] == "A" ? "B" : "A"
        var receiver = LiveFrameSeal(room: .canvas, encryption: phones.bob)
        #expect(throws: (any Error).self) { try take(&receiver, String(tampered), encryption: phones.bob) }

        phones.bob.install(phones.session(
            for: phones.pair.bob, epoch: phones.pair.epoch, key: phones.pair.shared, partnerRevoked: true))
        #expect(throws: ContentProtectionError.unverified) { try take(&receiver, sealed, encryption: phones.bob) }
    }

    @Test func aFrameOutsideTheFreshnessWindowIsRefused() throws {
        let phones = Phones()
        let late = Date.now.addingTimeInterval(-LiveFrameSeal.freshness - 5)
        var sender = LiveFrameSeal(room: .canvas, encryption: phones.alice, now: { late })
        let sealed = try sender.seal(Self.canary)
        #expect(throws: LiveFrameSeal.Refusal.outOfTime) {
            _ = try LiveFrameSeal.open(sealed, room: .canvas, encryption: phones.bob)
        }
    }

    @Test func aForgottenSessionCannotBeReplayed() throws {
        let phones = Phones()
        let start = Date.now.addingTimeInterval(-60)
        var receiver = LiveFrameSeal(room: .canvas, encryption: phones.bob)
        var first = LiveFrameSeal(room: .canvas, encryption: phones.alice, now: { start })
        let old = try first.seal(#"{"type":"hello"}"#)
        let oldNext = try first.seal(#"{"type":"ops"}"#)
        _ = try take(&receiver, old, encryption: phones.bob)
        for index in 1...64 {
            let at = start.addingTimeInterval(Double(index) / 10)
            var later = LiveFrameSeal(room: .canvas, encryption: phones.alice, now: { at })
            _ = try take(&receiver, later.seal(#"{"type":"hello"}"#), encryption: phones.bob)
        }
        // The first session was forgotten. Its frames, even one never heard, are older than what replaced it.
        #expect(throws: LiveFrameSeal.Refusal.replayed) { try take(&receiver, oldNext, encryption: phones.bob) }
        var fresh = LiveFrameSeal(room: .canvas, encryption: phones.alice)
        _ = try take(&receiver, fresh.seal(#"{"type":"hello"}"#), encryption: phones.bob)
    }

    @Test func theLargestFrameFitsTheRelayAndALargerOneIsNotSent() throws {
        let phones = Phones()
        var sender = LiveFrameSeal(room: .canvas, encryption: phones.alice)
        let largest = #"{"upserts":""# + String(repeating: "A", count: LiveFrameSeal.maxFrameBytes - 14) + #""}"#
        #expect(largest.utf8.count == LiveFrameSeal.maxFrameBytes)
        let sealed = try sender.seal(largest)
        // relay/src/room.ts `MAX_MESSAGE_BYTES`.
        #expect(sealed.utf8.count <= 4 * 1_048_576 + 65_536)
        #expect(sealed.utf8.count <= LiveFrameSeal.maxSealedBytes)
        #expect(throws: LiveFrameSeal.Refusal.tooLarge) { try sender.seal(largest + " ") }
        // JSON escaping doubles every quote, past what the relay forwards, so the frame is not sent.
        #expect(throws: LiveFrameSeal.Refusal.tooLarge) {
            try sender.seal(String(repeating: "\"", count: LiveFrameSeal.maxFrameBytes))
        }
    }

    @Test func aLockedPhoneSendsNothing() throws {
        let phones = Phones()
        phones.alice.lock()
        var sender = LiveFrameSeal(room: .canvas, encryption: phones.alice)
        #expect(throws: ContentProtectionError.locked) { try sender.seal(Self.canary) }
    }
}
