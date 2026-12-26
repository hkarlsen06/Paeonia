import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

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

    @Test(arguments: ["now", "morning", "at", "together", "open_when"])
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
        args["p_deliver_at"] = kind == "at" ? "2030-01-01T00:00:00.123Z" : nil
        args["p_occasion"] = kind == "open_when" ? "key:miss_me" : nil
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
        let sealed: Row = [
            "id": letterID.uuidString, "author_user_id": try alice.requireIdentity().userID.uuidString,
            "recipient_user_id": try bob.requireIdentity().userID.uuidString,
            "state": "sealed", "content_revision": operation.uuidString, "body": body, "template_key": card,
            "media_asset_id": asset.uuidString, "created_at": "2026-08-12T13:01:02.123Z",
        ]
        let sent = try #require(Wire.response(send, sealed, alice) as? Row)
        #expect(sent["body"] as? String == "Our first morning walk")
        #expect(sent["template_key"] as? String == "miss_you")
        try checkBeforeOpen(sealed, bob)
        try checkOpeningAndEdit(sealed, original: args, intent: intent, alice: alice, bob: bob)
    }

    /// The server moves a hidden letter by these, so they stay readable, in the names it knows. The
    /// time is told on Nepal's clock, which no Mac that runs this shares.
    @Test func whatAHiddenLetterWaitsForReachesTheServer() throws {
        let sender = try EncryptionFixture.makePair().alice
        let identity = try sender.requireIdentity()
        let visits = ["00000000-0000-0000-0000-000000000001", "00000000-0000-0000-0000-000000000002"]
        let goodbye = LetterGoodbye(
            day: LockScreenCalendarDate(year: 2_027, month: 3, day: 28), visitIDs: Set(visits.compactMap(UUID.init))
        )
        let sent = SentGoodbye(goodbye, arrives: .at(.now), partnerZone: TimeZone(identifier: "Asia/Kathmandu"))
        let wire = try Wire.request("letters:send_letter", [
            "p_expected_owner_id": identity.userID.uuidString,
            "p_expected_couple_id": try #require(identity.coupleID).uuidString,
            "p_letter_id": UUID().uuidString, "p_body": "A note", "p_template_key": "miss_you",
            "p_delivery_kind": "at", "p_deliver_at": "2030-01-01T00:00:00.123Z",
            "p_client_operation_id": UUID().uuidString,
            "p_goodbye": try JSONSerialization.jsonObject(with: JSONEncoder().encode(sent)),
        ], sender)
        #expect(wire["p_goodbye"] as? NSDictionary == [
            "visit_ids": visits, "last_day": "2027-03-28",
            "time_zone": "Asia/Kathmandu", "author_time_zone": TimeZone.current.identifier,
        ])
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

    /// The server learns that a letter waits for a moment. Every envelope has the same size, so
    /// nothing it stores tells the moments apart.
    @Test func theEnvelopeReadsForTheRecipientAndLooksTheSameForEveryMoment() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let longest = String(repeating: "🩷", count: LetterOccasion.maxOwnLength)
        var lengths = Set<Int>()
        for occasion in LetterOccasion.suggested + [
            .own("Open when you've passed your exam"), .own(longest), .own("\u{301}pne når det snør"), .own("\u{1F3FD}")
        ] {
            var args = try openWhen(occasion.wire, from: alice)
            let sent = try Wire.request("letters:send_letter", args, alice)
            let sealed = try #require(sent["p_occasion"] as? String)
            #expect(sealed.hasPrefix("p1.s."))
            lengths.insert(sealed.utf8.count)
            let row = try envelope(sealed, args, from: alice, to: bob)
            #expect(try #require(mailbox(forLater: row, bob).first)["occasion"] as? String == occasion.wire)
            #expect(try JSONDecoder().decode(LetterOccasion.self, from: JSONEncoder().encode(occasion)) == occasion)
            try refusesAnythingElse(with: row, sent, alice: alice, bob: bob)

            args["p_occasion"] = nil
            #expect(throws: ContentProtectionError.malformed) {
                _ = try Wire.request("letters:send_letter", args, alice)
            }
        }
        #expect(lengths.count == 1)
    }

    /// Nothing else of the letter may come with its envelope, and it is never the author's to open.
    private func refusesAnythingElse(
        with row: Row, _ sent: Row, alice: PaeoniaEncryption, bob: PaeoniaEncryption
    ) throws {
        for (key, value) in [
            ("body", sent["p_body"]), ("template_key", sent["p_template_key"]), ("state", "delivered"),
            ("media_asset_id", UUID().uuidString), ("created_at", "2026-08-12T13:01:02.123Z"),
            ("delivery_kind", NSNull()), ("content_revision", UUID().uuidString),
        ] as [(String, Any?)] {
            var altered = row
            altered[key] = value
            #expect(throws: ContentProtectionError.self) { _ = try mailbox(forLater: altered, bob) }
        }
        #expect(throws: ContentProtectionError.wrongContext) { _ = try mailbox(forLater: row, alice) }
    }

    private func openWhen(_ occasion: String, from alice: PaeoniaEncryption) throws -> Row {
        [
            "p_expected_owner_id": try alice.requireIdentity().userID.uuidString,
            "p_expected_couple_id": try #require(alice.requireIdentity().coupleID).uuidString,
            "p_letter_id": UUID().uuidString, "p_body": "Put on my grey sweater.", "p_template_key": "miss_you",
            "p_delivery_kind": "open_when", "p_client_operation_id": UUID().uuidString, "p_occasion": occasion,
        ]
    }

    private func envelope(
        _ sealed: String, _ args: Row, from alice: PaeoniaEncryption, to bob: PaeoniaEncryption
    ) throws -> Row {
        var row: Row = [
            "id": try #require(args["p_letter_id"]), "content_revision": try #require(args["p_client_operation_id"]),
            "author_user_id": try alice.requireIdentity().userID.uuidString,
            "recipient_user_id": try bob.requireIdentity().userID.uuidString,
            "state": "sealed", "delivery_kind": "open_when", "occasion": sealed,
        ]
        for hidden in [
            "body", "template_key", "media_asset_id", "created_at", "deliver_at", "delivered_at", "opened_at",
        ] { row[hidden] = NSNull() }
        return row
    }

    @Test func anEnvelopeFromANewerVersionStillShows() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let args = try openWhen("key:miss_me", from: alice)
        let newer = "key:first_snow".padding(toLength: LetterOccasion.sealedBytes, withPad: " ", startingAt: 0)
        let sealed = try alice.sealText(newer, for: ContentBinding(
            "letter_occasion", object: DailyProtection.id(args["p_letter_id"]).encryptionID,
            revision: DailyProtection.id(args["p_client_operation_id"]).encryptionID, audience: .shared
        ))
        let row = try envelope(sealed, args, from: alice, to: bob)
        #expect(try #require(mailbox(forLater: row, bob).first)["occasion"] is NSNull)
    }

    private func mailbox(forLater row: Row, _ reader: PaeoniaEncryption) throws -> [Row] {
        let empty: Row = ["letters": [Row]()]
        let result = try #require(Wire.live("letters:get_letters", [
            "waiting": [Row](), "for_later": [row], "received": empty, "sent": empty,
        ] as Row, reader) as? Row)
        return try #require(result["for_later"] as? [Row])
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
            ("p_delivery_kind", "open_when"), ("p_occasion", "key:miss_me"),
        ] {
            var invalid = arguments
            invalid[key] = change
            #expect(throws: ContentProtectionError.malformed) {
                _ = try Wire.request("letters:send_letter", invalid, alice)
            }
        }
    }
}
