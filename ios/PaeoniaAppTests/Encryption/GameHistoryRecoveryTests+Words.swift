import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated extension GameHistoryRecoveryTests {
    private func meld(_ me: PaeoniaEncryption, _ partner: PaeoniaEncryption) throws -> Row {
        let id = UUID().encryptionID
        var row: Row = ["state": "revealed", "id": id, "outcome": "match"]
        for (device, field) in [(me, "my_word"), (partner, "partner_word")] {
            let revision = UUID().encryptionID
            let binding = ContentBinding("mind_meld_word", object: id, revision: revision, audience: .gated)
            let text = "tea".padding(toLength: WordGameProtection.sealedWordBytes, withPad: " ", startingAt: 0)
            row[field] = try device.sealText(text, for: binding)
            row[field + "_revision"] = revision
        }
        return row
    }

    @Test func mindMeldKeepsNewGamesAndVerifiesBothWordsEvenWhenTheFirstIsLost() throws {
        let reset = Reset()
        let live = "mindMeld:get_mind_meld"
        let old = try meld(reset.alice, reset.bob)
        let active: Row = ["state": "playing", "rounds": [try meld(reset.reader, reset.partner)]]
        let ended: Row = ["state": "ended", "rounds": [old]]
        var screen = reset.screen
        screen["current"] = active
        screen["previous"] = ended
        let shown = try #require(open(live, screen, reset.reader, live: true) as? Row)
        #expect(shown["previous"] is NSNull)
        let current = try #require(shown["current"] as? Row)
        #expect((current["rounds"] as? [Row])?.first?["my_word"] as? String == "tea")
        let history = try #require(open("mindMeld:get_mind_meld_history",
                                        ["games": [ended, active]], reset.reader) as? Row)
        #expect((history["games"] as? [Row])?.count == 1)
        #expect(try open(chat, ["kind": "mind_meld", "result": ended], reset.reader) is NSNull)
        var tampered = old
        tampered["partner_word"] = try changed(old["partner_word"])
        screen["previous"] = ["state": "ended", "rounds": [tampered]] as Row
        #expect(throws: ContentProtectionError.invalidSignature) { try open(live, screen, reset.reader) }
        tampered["partner_word"] = NSNull()
        tampered["partner_word_revision"] = nil
        screen["previous"] = ["state": "ended", "rounds": [tampered]] as Row
        #expect(throws: ContentProtectionError.malformed) { try open(live, screen, reset.reader) }
        screen["previous"] = NSNull()
        screen["current"] = ["state": "playing", "rounds": [old]] as Row
        #expect(throws: ContentProtectionError.missingKey) { try open(live, screen, reset.reader) }
    }

    private func consensio(_ author: PaeoniaEncryption, _ partner: PaeoniaEncryption) throws -> Row {
        let id = UUID().encryptionID
        let revision = UUID().encryptionID
        let guessID = UUID().encryptionID
        var topic: Row = [
            "p_round_id": id, "p_client_operation_id": revision, "p_subject": "Camping",
            "p_left_end": "No", "p_right_end": "Yes", "p_spot": 30,
        ]
        var guess: Row = ["p_round_id": id, "p_client_operation_id": guessID, "p_guess": 33]
        try WordGameProtection.protect(path: "consensio:place_consensio_spot", arguments: &topic, encryption: author)
        try WordGameProtection.protect(path: "consensio:guess_consensio_spot", arguments: &guess, encryption: partner)
        return [
            "id": id, "placer_user_id": try author.requireIdentity().userID.encryptionID,
            "guesser_user_id": try partner.requireIdentity().userID.encryptionID,
            "topic_id": NSNull(), "language": NSNull(), "subject": NSNull(), "left_end": NSNull(),
            "right_end": NSNull(), "spot": NSNull(), "guess": NSNull(), "content_revision": revision,
            "sealed_topic": try #require(topic["p_sealed_topic"]), "sealed_spot": try #require(topic["p_sealed_spot"]),
            "sealed_guess": try #require(guess["p_sealed_guess"]), "guess_revision": guessID,
            "guessed_at": "2026-12-14T08:04:00Z", "distance": 3, "points": 5,
        ]
    }

    @Test func consensioChecksTheGuessAndRequiresTheSpotDescriptorAfterAnArchiveReset() throws {
        let reset = Reset()
        let old = try consensio(reset.alice, reset.bob)
        let fresh = try consensio(reset.reader, reset.partner)
        let path = "consensio:get_consensio_history"
        let page = try #require(open(path, ["rounds": [old, fresh]], reset.reader) as? Row)
        let rounds = try #require(page["rounds"] as? [Row])
        #expect(rounds.count == 1 && rounds.first?["subject"] as? String == "Camping")
        #expect(try open(chat, ["kind": "consensio", "result": old], reset.reader) is NSNull)
        var screen = reset.screen
        screen["current_round"] = fresh
        screen["previous_round"] = old
        let live = try #require(open("consensio:get_consensio", screen, reset.reader, live: true) as? Row)
        #expect(live["previous_round"] is NSNull && (live["current_round"] as? Row)?["guess"] as? Int == 33)
        var damaged = old
        damaged["sealed_guess"] = try changed(old["sealed_guess"])
        #expect(throws: ContentProtectionError.invalidSignature) { try open(path, ["rounds": [damaged]], reset.reader) }
        damaged = old
        damaged["sealed_spot"] = NSNull()
        #expect(throws: ContentProtectionError.malformed) { try open(path, ["rounds": [damaged]], reset.reader) }
        #expect(throws: ContentProtectionError.missingKey) {
            try open("consensio:guess_consensio_spot", old, reset.reader)
        }
    }
}
