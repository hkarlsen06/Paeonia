import Foundation
import Testing
@testable import PaeoniaApp

nonisolated struct DailyProtectionLetterTests {
    typealias Wire = DailyProtectionTests
    typealias Row = Wire.Row

    @Test func everyCardOccupiesTheSameNumberOfBytesAndReopensForItsAuthor() throws {
        let sender = try EncryptionFixture.makePair().alice
        let identity = try sender.requireIdentity()
        let partner = try #require(identity.partnerID)
        let couple = try #require(identity.coupleID)
        let id = UUID()
        var lengths = Set<Int>()
        for key in LetterTemplateKey.allCases {
            let operation = UUID()
            let args: Row = [
                "p_expected_owner_id": identity.userID.uuidString, "p_expected_couple_id": couple.uuidString,
                "p_letter_id": id.uuidString, "p_body": "A note", "p_template_key": key.rawValue,
                "p_delivery_kind": "now", "p_client_operation_id": operation.uuidString,
            ]
            let sent = try Wire.request("letters:send_letter", args, sender)
            let card = try #require(sent["p_template_key"] as? String)
            lengths.insert(card.utf8.count)
            let row: Row = [
                "id": id.uuidString, "author_user_id": identity.userID.uuidString,
                "recipient_user_id": partner.uuidString, "state": "delivered",
                "content_revision": operation.uuidString, "body": try #require(sent["p_body"]), "template_key": card,
            ]
            let receipt = try #require(Wire.response("letters:send_letter", row, sender) as? Row)
            #expect(receipt["template_key"] as? String == key.rawValue)
        }
        #expect(lengths.count == 1)
    }

    @Test(arguments: ["now", "morning", "at", "together"])
    func letterIntentIncludesTheActionScheduleAndPhoto(_ kind: String) throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let letterID = UUID()
        let asset = UUID()
        let operation = UUID()
        var args: Row = [
            "p_expected_owner_id": try alice.requireIdentity().userID.uuidString,
            "p_expected_couple_id": try #require(alice.requireIdentity().coupleID).uuidString,
            "p_letter_id": letterID.uuidString, "p_body": "Our first morning walk", "p_template_key": "miss_you",
            "p_delivery_kind": kind, "p_media_asset_id": asset.uuidString,
            "p_client_operation_id": operation.uuidString,
        ]
        if kind == "at" { args["p_deliver_at"] = "2030-01-01T00:00:00.123Z" }
        let send = "letters:send_letter"
        let wire = try Wire.request(send, args, alice)
        #expect(wire["p_expected_owner_id"] == nil && wire["p_expected_couple_id"] == nil)
        #expect(throws: ContentProtectionError.wrongContext) { _ = try Wire.request(send, args, bob) }
        let retry = try Wire.request(send, args, alice)
        #expect(NSDictionary(dictionary: wire).isEqual(to: retry))
        let body = try #require(wire["p_body"] as? String)
        let card = try #require(wire["p_template_key"] as? String)
        #expect(body.hasPrefix("p1.g.") && card.hasPrefix("p1.g."))
        #expect(!body.contains("morning walk") && !card.contains("miss_you"))
        let when = kind == "at" ? "1893456000123" : "-"
        let intent = [letterID.encryptionID, "send", kind, when, asset.encryptionID].joined(separator: ":")
        let proof = try #require(wire["p_delivery_proof"] as? String)
        #expect(try alice.inspect(proof).binding == ContentBinding(
            "letter_delivery", object: intent, revision: operation.encryptionID, audience: .gated
        ))
        let author = try alice.requireIdentity().userID
        let recipient = try bob.requireIdentity().userID
        let sealed: Row = [
            "id": letterID.uuidString, "author_user_id": author.uuidString, "recipient_user_id": recipient.uuidString,
            "state": "sealed", "content_revision": operation.uuidString, "body": body, "template_key": card,
            "media_asset_id": asset.uuidString, "created_at": "2026-08-12T13:01:02.123Z",
        ]
        let sent = try #require(Wire.response(send, sealed, alice) as? Row)
        #expect(sent["body"] as? String == "Our first morning walk")
        #expect(sent["template_key"] as? String == "miss_you")
        try checkBeforeOpen(sealed, bob)
        try checkOpeningAndEdit(sealed, original: args, intent: intent, alice: alice, bob: bob)
    }

    private func checkBeforeOpen(_ sealed: Row, _ bob: PaeoniaEncryption) throws {
        let older = "letters:get_older_letters"
        #expect(throws: ContentProtectionError.wrongContext) {
            _ = try Wire.response(older, ["letters": [sealed]], bob)
        }

        var delivery = sealed
        delivery["state"] = "delivered"
        delivery.removeValue(forKey: "content_revision")
        for field in ["body", "template_key", "media_asset_id", "created_at"] {
            delivery[field] = NSNull()
        }
        let mailbox: Row = [
            "waiting": [delivery], "received": ["letters": [delivery]], "sent": ["letters": [Row]()],
        ]
        let delivered = try #require(Wire.live("letters:get_letters", mailbox, bob) as? Row)
        #expect(NSDictionary(dictionary: delivered).isEqual(to: mailbox))
        for key in ["body", "template_key", "media_asset_id", "created_at", "content_revision"] {
            var early = delivery
            early[key] = sealed[key]
            #expect(throws: ContentProtectionError.wrongContext) {
                _ = try Wire.live(older, ["letters": [early]], bob)
            }
        }
    }

    private func checkOpeningAndEdit(
        _ sealed: Row, original: Row, intent: String, alice: PaeoniaEncryption, bob: PaeoniaEncryption
    ) throws {
        var args = original
        let card = try #require(sealed["template_key"] as? String)
        let open = "letters:open_letter"
        var released = sealed
        released["state"] = "opened"
        let opened = try #require(Wire.response(open, released, bob) as? Row)
        #expect(opened["body"] as? String == "Our first morning walk")
        #expect(opened["template_key"] as? String == "miss_you")
        #expect(opened["media_asset_id"] as? String == original["p_media_asset_id"] as? String)
        for (key, change) in [
            ("id", UUID().uuidString), ("content_revision", UUID().uuidString), ("body", card),
            ("template_key", "blank"), ("recipient_user_id", UUID().uuidString),
        ] {
            var altered = released
            altered[key] = change
            #expect(throws: ContentProtectionError.self) { _ = try Wire.response(open, altered, bob) }
        }

        args["p_client_operation_id"] = UUID().uuidString
        args["p_template_key"] = "blank"
        args["p_body"] = "Our first evening walk"
        let edited = try Wire.request("letters:edit_letter", args, alice)
        let editedCard = try #require(edited["p_template_key"] as? String)
        #expect(editedCard.utf8.count == card.utf8.count)
        let editProof = try #require(edited["p_delivery_proof"] as? String)
        let editIntent = intent.replacingOccurrences(of: ":send:", with: ":edit:")
        #expect(try alice.inspect(editProof).binding.object == editIntent)
        released["template_key"] = editedCard
        #expect(throws: ContentProtectionError.wrongContext) { _ = try Wire.response(open, released, bob) }
    }

    @Test func rejectsInvalidCardBodyAndScheduleBeforeSending() throws {
        let alice = try EncryptionFixture.makePair().alice
        let arguments: Row = [
            "p_expected_owner_id": try alice.requireIdentity().userID.uuidString,
            "p_expected_couple_id": try #require(alice.requireIdentity().coupleID).uuidString,
            "p_letter_id": UUID().uuidString, "p_client_operation_id": UUID().uuidString, "p_template_key": "thank_you",
            "p_delivery_kind": "together", "p_body": "Valid letter",
        ]
        for (key, change) in [
            ("p_body", ""), ("p_body", String(repeating: "❤️", count: 1_001)), ("p_template_key", "invented"),
            ("p_delivery_kind", "at"), ("p_deliver_at", "2030-02-05T00:00:00Z"),
        ] {
            var invalid = arguments
            invalid[key] = change
            #expect(throws: ContentProtectionError.malformed) {
                _ = try Wire.request("letters:send_letter", invalid, alice)
            }
        }
    }
}
