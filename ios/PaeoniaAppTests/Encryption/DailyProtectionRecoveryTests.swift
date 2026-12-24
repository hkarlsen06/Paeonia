import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct DailyProtectionRecoveryTests {
    typealias Wire = DailyProtectionTests
    typealias Row = Wire.Row

    /// Both people have a new relationship key. Only the old shared key and
    /// specific released items, never the previous archive, came back to Bob.
    struct Recovery {
        let pair = EncryptionFixture.Pair()
        let author = PaeoniaEncryption.inMemory()
        let original = PaeoniaEncryption.inMemory()
        let recovered = PaeoniaEncryption.inMemory()
        var session: EncryptionSession

        init() throws {
            let old = pair.session(for: pair.bob)
            let fresh = EncryptionFixture.Member()
            let participant = pair.alice
            let next = UUID()
            let identity = EncryptionIdentity(
                userID: pair.bob.id, deviceID: fresh.device, coupleID: pair.couple,
                partnerID: participant.id, epochID: next
            )
            var known = old.signers
            known[fresh.device] = VerifiedSigner(
                author: pair.bob.id, archive: fresh.archive, key: fresh.signing.publicKey
            )
            session = EncryptionSession(
                identity: identity, archiveID: fresh.archive, archiveKey: fresh.key, signingKey: fresh.signing,
                archives: [fresh.archive: fresh.key], epochs: [next: SymmetricKey(size: .bits256)],
                signers: known, released: [pair.epoch: try old.sharedKey(for: pair.epoch)], hasReplacedKeys: true
            )
            author.install(pair.session(for: participant))
            original.install(old)
            recovered.install(session)
        }

        mutating func release(_ wire: Any?) throws {
            let header = try author.inspect(#require(wire as? String))
            session.releasedItems[header.encoded.transcriptHash] = try pair.session(for: pair.alice)
                .wrappingKey(for: header)
            recovered.install(session)
        }

        func answer(instance: UUID, using phone: PaeoniaEncryption, text: String) throws -> Row {
            let writer = try phone.requireIdentity().userID
            let answer = UUID()
            let revision = UUID()
            let args: Row = [
                "p_instance_id": instance.encryptionID, "p_client_operation_id": revision.encryptionID,
                "p_payload": [
                    "answer_id": answer.encryptionID, "expected_couple_id": pair.couple.encryptionID,
                    "expected_owner_id": writer.encryptionID, "text": text, "option_choice": "a",
                ],
            ]
            let sent = try Wire.request(Wire.submit, args, phone)
            let fields = try #require(sent["p_payload"] as? Row)
            return [
                "answer_user_id": writer.encryptionID, "answer_id": answer.encryptionID,
                "couple_day_id": UUID().encryptionID, "instance_id": instance.encryptionID,
                "answered_at": "2026-12-10T12:00:00.000Z", "answer_revision": revision.encryptionID,
                "is_own_answer": writer == pair.bob.id, "can_view_answer": true,
                "text_body": try #require(fields["text"]), "selected_option": try #require(fields["option_choice"]),
                "media_asset_ids": [String](),
            ]
        }

        func letter(_ body: String, using phone: PaeoniaEncryption) throws -> Row {
            let user = try phone.requireIdentity()
            let revision = UUID()
            let id = UUID()
            let fields = try Wire.request("letters:send_letter", [
                "p_expected_owner_id": user.userID.encryptionID, "p_expected_couple_id": pair.couple.encryptionID,
                "p_letter_id": id.encryptionID, "p_body": body,
                "p_template_key": LetterTemplateKey.allCases[0].rawValue,
                "p_delivery_kind": "now", "p_client_operation_id": revision.encryptionID,
            ], phone)
            return [
                "id": id.encryptionID, "state": "opened", "author_user_id": user.userID.encryptionID,
                "recipient_user_id": try #require(user.partnerID).encryptionID,
                "content_revision": revision.encryptionID,
                "template_key": try #require(fields["p_template_key"]), "body": try #require(fields["p_body"]),
                "media_asset_id": UUID().encryptionID, "created_at": "2026-12-10T12:00:00.000Z",
            ]
        }
    }
}

nonisolated extension DailyProtectionRecoveryTests {
    @Test func missingAndReleasedAnswersShareAPageWithANewerWrite() throws {
        var fixture = try Recovery()
        let round = UUID()
        let mine = try fixture.answer(instance: round, using: fixture.original, text: "Earlier from me")
        let theirs = try fixture.answer(instance: round, using: fixture.author, text: "Earlier from them")
        try fixture.release(theirs["text_body"])
        try fixture.release(theirs["selected_option"])
        let next = try fixture.answer(instance: UUID(), using: fixture.recovered, text: "A new reply")
        let page: Row = ["answer_details": [mine, theirs, next], "reactions": [Row]()]
        let client = fixture.recovered
        let raw = try #require(Wire.response(Wire.today, [page], client) as? [Row])
        let details = try #require(raw.first?["answer_details"] as? [Row])
        try #require(details.count == 3)
        #expect(details[0]["unreadable"] as? Bool == true)
        #expect(details[0]["answer_id"] as? String == mine["answer_id"] as? String)
        #expect(details[0]["text_body"] is NSNull && details[0]["selected_option"] is NSNull)
        #expect(details[1]["text_body"] as? String == "Earlier from them")
        #expect(details[2]["text_body"] as? String == "A new reply")
        let chat = try #require(Wire.live("dailyQuestionChat:get_daily_question_chat", page, client) as? Row)
        #expect((chat["answer_details"] as? NSArray)?.isEqual(to: details) == true)
        let history: Row = ["rows": [mine, theirs, next], "cursor": "kept"]
        let opened = try #require(Wire.response("daily:get_daily_answer_history_details", history, client) as? Row)
        #expect(opened["cursor"] as? String == "kept")
        #expect((opened["rows"] as? NSArray)?.isEqual(to: details) == true)
    }

    @Test func missingLetterPreservesTheCursorThenOpensAfterACompleteGrant() throws {
        var fixture = try Recovery()
        let missing = try fixture.letter("Later", using: fixture.author)
        let readable = try fixture.letter("Now", using: fixture.author)
        for field in ["template_key", "body"] { try fixture.release(readable[field]) }
        let client = fixture.recovered
        let cursor = ["at": "2026-12-10T12:00:00.000Z", "id": try #require(missing["id"] as? String)]
        let page: Row = ["letters": [readable, missing], "next_before": cursor]
        let newer = try fixture.letter("New from me", using: client)
        let box: Row = ["waiting": [Row](), "received": page, "sent": ["letters": [newer]]]
        let live = try #require(Wire.live("letters:get_letters", box, client) as? Row)
        let old = try #require(Wire.response("letters:get_older_letters", page, client) as? Row)
        #expect((live["received"] as? NSDictionary)?.isEqual(to: old) == true)
        #expect(old["next_before"] as? [String: String] == cursor)
        let letters = try #require(old["letters"] as? [Row])
        try #require(letters.count == 2)
        #expect(letters[0]["body"] as? String == "Now")
        #expect(letters[1]["id"] as? String == missing["id"] as? String)
        #expect(letters[1]["unreadable"] as? Bool == true)
        for field in ["template_key", "body", "media_asset_id"] { #expect(letters[1][field] is NSNull) }
        try fixture.release(missing["body"])
        let partial = try #require(Wire.response("letters:open_letter", missing, client) as? Row)
        #expect(partial["unreadable"] as? Bool == true && partial["body"] is NSNull)
        try fixture.release(missing["template_key"])
        let opened = try #require(Wire.response("letters:open_letter", missing, client) as? Row)
        #expect(opened["body"] as? String == "Later")
        #expect(opened["unreadable"] == nil)
    }

    @Test func aMissingKeyCannotHideTamperingOrBypassRevealRules() throws {
        let fixture = try Recovery()
        let client = fixture.recovered
        let round = UUID()
        var mine = try fixture.answer(instance: round, using: fixture.original, text: "Own")
        let theirs = try fixture.answer(instance: round, using: fixture.author, text: "Partner")
        mine["selected_option"] = theirs["selected_option"]
        #expect(throws: ContentProtectionError.wrongContext) {
            try Wire.response(Wire.today, [["answer_details": [mine, theirs]]], client)
        }
        #expect(throws: ContentProtectionError.wrongContext) {
            try Wire.response(Wire.today, [["answer_details": [theirs]]], client)
        }
        var letter = try fixture.letter("Original", using: fixture.author)
        letter["body"] = "A plaintext replacement"
        #expect(throws: (any Error).self) { try Wire.live("letters:get_older_letters", ["letters": [letter]], client) }
        letter["state"] = "delivered"
        #expect(throws: ContentProtectionError.wrongContext) {
            try Wire.response("letters:open_letter", letter, client)
        }
    }

    @Test func previewsNeverUseAnIncompleteAnswerOrADecryptedPartAsTheAnswer() throws {
        var fixture = try Recovery()
        let round = UUID()
        let mine = try fixture.answer(instance: round, using: fixture.original, text: "A private caption")
        let theirs = try fixture.answer(instance: round, using: fixture.author, text: "A shared moment")
        try fixture.release(mine["text_body"])
        try fixture.release(theirs["text_body"])
        try fixture.release(theirs["selected_option"])
        let client = fixture.recovered
        func summary(_ answer: Row) throws -> Row {
            [
                "user_id": try #require(answer["answer_user_id"]), "answer_id": try #require(answer["answer_id"]),
                "answer_revision": try #require(answer["answer_revision"]), "text": try #require(answer["text_body"]),
                "selected_option": try #require(answer["selected_option"]), "has_photo": true, "has_voice": false,
            ]
        }
        let moment: Row = [
            "kind": "question", "question": [
                "instance_id": round.encryptionID,
                "own_answer": try summary(mine), "partner_answer": try summary(theirs),
            ] as Row,
        ]
        let old = try #require(Wire.live("lookBack:get_look_back", ["item": moment], client) as? Row)
        let recap = try #require(Wire.response("recap:get_recap_moments", [moment], client) as? [Row])
        let first = try #require(recap.first)
        #expect((old["item"] as? NSDictionary)?.isEqual(to: first) == true)
        let question = try #require(recap.first?["question"] as? Row)
        let own = try #require(question["own_answer"] as? Row)
        #expect(own["unreadable"] as? Bool == true && own["text"] is NSNull)
        #expect(own["has_photo"] as? Bool == false)
        #expect((question["partner_answer"] as? Row)?["text"] as? String == "A shared moment")
        try favorite(mine, client: client)
    }

    private func favorite(_ answer: Row, client: PaeoniaEncryption) throws {
        let summary: Row = [
            "author_user_id": try #require(answer["answer_user_id"]),
            "instance_id": try #require(answer["instance_id"]),
            "answer_revision": try #require(answer["answer_revision"]),
            "answer_text": try #require(answer["text_body"]),
            "selected_option": try #require(answer["selected_option"]), "option_en": NSNull(), "option_nb": NSNull(),
            "option_labels": ["option_a_en": "Yes", "option_a_nb": "Ja"],
        ]
        let item: Row = [
            "kind": "daily_answer", "target_id": try #require(answer["answer_id"]), "summary": summary,
        ]
        let rows = try #require(Wire.response("favorites:get_favorite_summaries", [item], client) as? [Row])
        let opened = try #require(rows.first?["summary"] as? Row)
        #expect(opened["unreadable"] as? Bool == true)
        #expect(opened["answer_text"] is NSNull && opened["option_en"] is NSNull && opened["option_nb"] is NSNull)
        #expect(opened["selected_option"] == nil && opened["option_labels"] == nil)
    }

    @Test func invalidSignaturesAndUntrustedMarkersFailEvenWhenHistoryIsMissing() throws {
        let fixture = try Recovery()
        let client = fixture.recovered
        let older = "letters:get_older_letters"
        var letter = try fixture.letter("The original", using: fixture.author)
        let keys = fixture.session
        let unverified = PaeoniaEncryption.inMemory()
        unverified.install(EncryptionSession(
            identity: keys.identity, archiveID: keys.archiveID, archiveKey: keys.archiveKey,
            signingKey: keys.signingKey, archives: keys.archives, epochs: keys.epochs,
            signers: keys.signers.filter { $0.key != fixture.pair.alice.device }
        ))
        #expect(throws: ContentProtectionError.unverified) {
            try Wire.live(older, ["letters": [letter]], unverified)
        }
        let body = try #require(letter["body"] as? String)
        let segments = body.split(separator: ".").map(String.init)
        let signature = try #require(segments.last)
        letter["body"] = (segments.dropLast() + [(signature.first == "A" ? "B" : "A") + signature.dropFirst()])
            .joined(separator: ".")
        #expect(throws: ContentProtectionError.invalidSignature) {
            try Wire.response(older, ["letters": [letter]], client)
        }
        letter["body"] = body
        letter["unreadable"] = true
        #expect(throws: ContentProtectionError.wrongContext) {
            try Wire.response(older, ["letters": [letter]], client)
        }
        let sent = try fixture.letter("No older key", using: fixture.original)
        for route in ["letters:send_letter", "letters:edit_letter"] {
            #expect(throws: ContentProtectionError.missingKey) { try Wire.response(route, sent, client) }
        }
    }

    @Test func anUnavailableFirstDayDraftCannotBeGranted() throws {
        let fixture = try Recovery()
        let version = UUID()
        let revision = UUID()
        let pair = fixture.pair
        let saved = try Wire.request("firstDay:save_first_day_answer", [
            "p_expected_owner_id": pair.bob.id.encryptionID, "p_client_operation_id": revision.encryptionID,
            "p_question_version_id": version.encryptionID, "p_text": "From the first day",
        ], fixture.original)
        let wire = try #require(saved["p_text"] as? String)
        let question: Row = [
            "answer_text": wire, "question_version_id": version.encryptionID, "answer_revision": revision.encryptionID,
            "prompt_en": "Earlier", "prompt_nb": "Tidligere",
        ]
        let client = fixture.recovered
        let draft: Row = ["question": question, "drawing": NSNull()]
        let read = try #require(Wire.live("firstDay:get_first_day_draft", draft, client) as? Row)
        let opened = try #require(read["question"] as? Row)
        #expect(opened["unreadable"] as? Bool == true && opened["answer_text"] is NSNull)
        let request: Row = [
            "p_couple_id": pair.couple.encryptionID, "p_partner_user_id": pair.alice.id.encryptionID,
            "p_instance_id": UUID().encryptionID, "p_answer_id": UUID().encryptionID,
            "p_answer_revision": revision.encryptionID, "p_text": wire, "p_question_version_id": version.encryptionID,
            "p_expected_epoch": try #require(client.requireIdentity().epochID).encryptionID,
        ]
        #expect(throws: ContentProtectionError.missingKey) {
            try Wire.request("firstDay:grant_first_day_answer", request, client)
        }
    }

    @Test func anIncompleteMediaAnswerCannotShowTheAttachmentOrItsDescription() throws {
        var fixture = try Recovery()
        let instance = UUID()
        let user = fixture.pair.bob
        let answer = UUID()
        let operation = UUID()
        let asset = UUID()
        let args: Row = [
            "p_instance_id": instance.encryptionID, "p_client_operation_id": operation.encryptionID,
            "p_payload": [
                "expected_owner_id": user.id.encryptionID, "expected_couple_id": fixture.pair.couple.encryptionID,
                "answer_id": answer.encryptionID, "media_asset_ids": [asset.encryptionID],
                "text": "Photo from the garden", "media_accessibility_text": "An orange tulip",
            ] as Row,
        ]
        let sent = try Wire.request(Wire.submit, args, fixture.original)
        let payload = try #require(sent["p_payload"] as? Row)
        try fixture.release(payload["text"])
        let detail: Row = [
            "answer_id": answer.encryptionID, "instance_id": instance.encryptionID,
            "answer_revision": operation.encryptionID, "answer_user_id": user.id.encryptionID,
            "is_own_answer": true, "can_view_answer": true, "text_body": try #require(payload["text"]),
            "media_asset_ids": [asset.encryptionID],
            "media_accessibility_text": try #require(payload["media_accessibility_text"]),
        ]
        let page = [["answer_details": [detail]]]
        let result = try #require(Wire.live(Wire.today, page, fixture.recovered) as? [Row])
        let opened = try #require((result.first?["answer_details"] as? [Row])?.first)
        #expect(opened["unreadable"] as? Bool == true)
        #expect(opened["media_asset_ids"] as? [String] == [])
        #expect(opened["text_body"] is NSNull && opened["media_accessibility_text"] is NSNull)
    }

#if os(iOS)
    @Test @MainActor func answerAndLetterModelsCarryTheDeviceLocalStateWithoutAnEditableBody() throws {
        let fixture = try Recovery()
        let client = fixture.recovered
        let own = try fixture.answer(instance: UUID(), using: fixture.original, text: "Earlier")
        let result = try Wire.response("daily:get_daily_answer_history_details", ["rows": [own]], client)
        let history = try #require(result as? Row)
        let decoder = PaeoniaConvexClient.decoder
        let details = try decoder.decode(
            [DailyAnswerDetailRow].self, from: JSONSerialization.data(withJSONObject: try #require(history["rows"]))
        )
        let answer = try #require(details.first?.detail)
        #expect(answer.canViewAnswer && answer.unreadable == true)
        #expect(answer.textBody == nil && answer.selectedOption == nil && !answer.hasMedia)
        var letter = try fixture.letter("Earlier letter", using: fixture.original)
        letter["state"] = "sealed"
        letter["delivery_kind"] = "now"
        let sent = try Wire.live("letters:get_older_letters", ["letters": [letter]], client)
        let page = try decoder.decode(MailPage.self, from: JSONSerialization.data(withJSONObject: sent))
        let decoded = try #require(page.letters.first)
        #expect(decoded.unreadable == true && decoded.state == .sealed)
        #expect(decoded.body == nil && decoded.templateKey == nil && decoded.mediaAssetID == nil)
        #expect(LetterDraft(changing: decoded) == nil)
    }
#endif
}
