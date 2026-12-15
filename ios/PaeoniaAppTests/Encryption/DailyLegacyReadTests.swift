import Foundation
import Testing
@testable import PaeoniaApp

/// An older record its author has not yet sealed on a trusted phone arrives as an empty placeholder.
/// It must read exactly like a missing key and must not stall the partner's readable records beside it.
nonisolated struct DailyLegacyReadTests {
    typealias Wire = DailyProtectionTests
    typealias Row = Wire.Row
    static let answerFeeds = [
        Wire.today, "daily:get_daily_challenge_snapshot", "daily:start_daily_challenge_snapshot",
        "daily:shuffle_daily_question_snapshot",
    ]

    static func withheldAnswer(by author: UUID, in instance: UUID, own: Bool) -> Row {
        [
            "instance_id": instance.encryptionID, "answer_id": UUID().encryptionID,
            "answer_user_id": author.encryptionID, "couple_day_id": UUID().encryptionID,
            "is_own_answer": own, "can_view_answer": true, "legacy_withheld": true,
            "text_body": NSNull(), "selected_user_id": NSNull(), "selected_option": NSNull(),
            "media_accessibility_text": NSNull(), "media_asset_ids": [String](),
        ]
    }

    static func withheldLetter(from author: UUID, to recipient: UUID, state: String = "opened") -> Row {
        [
            "id": UUID().encryptionID, "author_user_id": author.encryptionID, "state": state,
            "recipient_user_id": recipient.encryptionID, "legacy_withheld": true,
            "template_key": NSNull(), "body": NSNull(), "media_asset_id": NSNull(),
            "created_at": "2026-11-02T08:00:00.000Z",
        ]
    }

    static func letter(_ body: String, using phone: PaeoniaEncryption, state: String = "opened") throws -> Row {
        let user = try phone.requireIdentity()
        let couple = try #require(user.coupleID)
        let id = UUID()
        let revision = UUID()
        let sent = try Wire.request("letters:send_letter", [
            "p_expected_owner_id": user.userID.encryptionID, "p_expected_couple_id": couple.encryptionID,
            "p_letter_id": id.encryptionID, "p_body": body, "p_template_key": "birthday",
            "p_delivery_kind": "now", "p_client_operation_id": revision.encryptionID,
        ], phone)
        return [
            "id": id.encryptionID, "state": state, "author_user_id": user.userID.encryptionID,
            "recipient_user_id": try #require(user.partnerID).encryptionID, "content_revision": revision.encryptionID,
            "template_key": try #require(sent["p_template_key"]), "body": try #require(sent["p_body"]),
            "media_asset_id": NSNull(), "created_at": "2026-12-10T12:00:00.000Z",
        ]
    }

    static func changed(_ row: Row, _ changes: Row) -> Row {
        row.merging(changes) { _, new in new }
    }

    static func without(_ row: Row, _ keys: [String]) -> NSDictionary {
        NSDictionary(dictionary: row.filter { !keys.contains($0.key) })
    }

    /// The signature segment is the last one. Changing it must still fail beside a placeholder.
    static func forged(_ wire: Any?) throws -> String {
        let segments = try #require(wire as? String).split(separator: ".").map(String.init)
        let signature = try #require(segments.last)
        return (segments.dropLast() + [(signature.first == "A" ? "B" : "A") + signature.dropFirst()])
            .joined(separator: ".")
    }

    static func expectPlaceholder(_ row: Row?, empty: [String]) {
        #expect(row?["unreadable"] as? Bool == true)
        #expect(row?["legacy_withheld"] == nil)
        for field in empty { #expect(row?[field] is NSNull, "\(field)") }
    }

    /// Plaintext, a sealed sibling, an opening revision or a loose marker all fail the whole read.
    static var markerForgeries: [Row] {
        [
            ["legacy_withheld": 1], ["legacy_withheld": "true"], ["legacy_withheld": false],
            ["legacy_withheld": NSNull()], ["unreadable": true],
        ]
    }
}

// MARK: - Answer feeds

nonisolated extension DailyLegacyReadTests {
    @Test func eachPartnersWithheldAnswerLeavesTheOtherReadableOnEveryAnswerFeed() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let me = try bob.requireIdentity().userID
        let partner = try alice.requireIdentity().userID
        let waiting = UUID()
        let mineValid = try Wire.Answer(bob, instance: waiting, fields: ["text": "Mine, sealed"])
        let theirsOld = Self.withheldAnswer(by: partner, in: waiting, own: false)
        let migrated = UUID()
        let theirsValid = try Wire.Answer(alice, instance: migrated, fields: ["option_choice": "b"])
        let mineOld = Self.withheldAnswer(by: me, in: migrated, own: true)
        let details = [mineValid.detail(own: true), theirsOld, theirsValid.detail(own: false), mineOld]
        let page: Row = ["answer_details": details, "reactions": [Row]()]
        let live = try #require(Wire.live(Wire.today, [page], bob) as? [Row])
        let opened = try #require(live.first?["answer_details"] as? [Row])
        try #require(opened.count == 4)
        #expect(opened[0]["text_body"] as? String == "Mine, sealed")
        #expect(opened[2]["selected_option"] as? String == "b")
        for index in [1, 3] {
            Self.expectPlaceholder(opened[index], empty: ["text_body", "selected_option", "media_accessibility_text"])
            #expect(opened[index]["answer_id"] as? String == details[index]["answer_id"] as? String)
            #expect(opened[index]["media_asset_ids"] as? [String] == [])
        }
        for path in Self.answerFeeds {
            let snapshot = try #require(Wire.response(path, [page], bob) as? [Row])
            #expect(NSArray(array: snapshot).isEqual(to: live))
        }
        let chat = try #require(Wire.live("dailyQuestionChat:get_daily_question_chat", page, bob) as? Row)
        #expect((chat["answer_details"] as? NSArray)?.isEqual(to: opened) == true)
        let rows: Row = ["rows": details, "cursor": "kept"]
        let history = try #require(Wire.response("daily:get_daily_answer_history_details", rows, bob) as? Row)
        #expect(history["cursor"] as? String == "kept")
        #expect((history["rows"] as? NSArray)?.isEqual(to: opened) == true)
    }

    @Test func aWithheldTopicAnswerSitsBesideAReadableOne() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let topic = UUID()
        let instance = UUID()
        let theirs = try Wire.Answer(alice, instance: instance, topic: topic, fields: ["text": "Proposed"])
        let mine = Self.withheldAnswer(by: try bob.requireIdentity().userID, in: instance, own: true)
        let page: Row = ["answer_details": [theirs.detail(own: false), mine]]
        let result = try #require(Wire.live("topics:get_topic", page, bob) as? Row)
        let opened = try #require(result["answer_details"] as? [Row])
        #expect(opened.first?["text_body"] as? String == "Proposed")
        Self.expectPlaceholder(opened.last, empty: ["text_body"])
        let http = try #require(Wire.response("topics:get_topic", page, bob) as? Row)
        #expect(NSDictionary(dictionary: http).isEqual(to: result))
        let topicked = Self.changed(mine, ["answer_topic_id": topic.encryptionID])
        #expect(throws: ContentProtectionError.wrongContext) {
            try Wire.live("topics:get_topic", ["answer_details": [theirs.detail(own: false), topicked]], bob)
        }
    }

    @Test func aWithheldAnswerReadsExactlyLikeAMissingKey() throws {
        let fixture = try DailyProtectionRecoveryTests.Recovery()
        let client = fixture.recovered
        let round = UUID()
        let missing = try fixture.answer(instance: round, using: fixture.original, text: "Before recovery")
        var withheld = missing
        withheld["answer_revision"] = nil
        withheld["legacy_withheld"] = true
        for field in ["text_body", "selected_option"] { withheld[field] = NSNull() }
        func read(_ row: Row) throws -> Row {
            let page = try #require(Wire.response(Wire.today, [["answer_details": [row]]], client) as? [Row])
            return try #require((page.first?["answer_details"] as? [Row])?.first)
        }
        #expect(Self.without(try read(missing), ["answer_revision"]).isEqual(to: try read(withheld)))
    }

    @Test func aPlaceholderCannotCarryContentOrOpenLikeAnAnswer() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let me = try bob.requireIdentity().userID
        let instance = UUID()
        let sealed = try Wire.Answer(alice, instance: instance, fields: ["text": "Partner", "option_choice": "a"])
        let own = Self.withheldAnswer(by: me, in: instance, own: true)
        func read(_ rows: [Row]) throws { _ = try Wire.live(Wire.today, [["answer_details": rows]], bob) }
        try read([own, sealed.detail(own: false)])
        let forgeries: [Row] = Self.markerForgeries + [
            ["text_body": "plaintext"], ["text_body": try #require(sealed.content["text"])],
            ["selected_option": "a"], ["selected_option": try #require(sealed.content["option_choice"])],
            ["selected_user_id": me.encryptionID], ["media_accessibility_text": "A tulip"],
            ["media_asset_ids": [UUID().encryptionID]], ["answer_revision": sealed.operation.encryptionID],
            ["answer_topic_id": UUID().encryptionID], ["media_kind": "photo"], ["option_labels": ["a": "Yes"]],
            ["answer_id": "not-an-id"], ["is_own_answer": false], ["answer_user_id": UUID().encryptionID],
            ["can_view_answer": false],
        ]
        for forgery in forgeries {
            #expect(throws: ContentProtectionError.self, "\(forgery)") {
                try read([Self.changed(own, forgery), sealed.detail(own: false)])
            }
        }
        // A partner's placeholder still needs the reader's own visible answer in the round.
        let theirs = Self.withheldAnswer(by: try alice.requireIdentity().userID, in: instance, own: false)
        #expect(throws: ContentProtectionError.wrongContext) { try read([theirs]) }
        var forged = sealed.detail(own: false)
        forged["text_body"] = try Self.forged(forged["text_body"])
        #expect(throws: ContentProtectionError.invalidSignature) { try read([own, forged]) }
        let misattributed = Self.changed(sealed.detail(own: true), ["answer_user_id": me.encryptionID])
        #expect(throws: (any Error).self) { try read([own, misattributed]) }
    }
}

// MARK: - Letters, first-day drafts and previews

nonisolated extension DailyLegacyReadTests {
    @Test func withheldLettersLeaveTheMailboxReadable() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let me = try bob.requireIdentity().userID
        let partner = try alice.requireIdentity().userID
        let readable = try Self.letter("Still here", using: alice)
        let older = Self.withheldLetter(from: partner, to: me)
        let mineOld = Self.withheldLetter(from: me, to: partner, state: "sealed")
        let arrived: Row = [
            "id": UUID().encryptionID, "author_user_id": partner.encryptionID, "recipient_user_id": me.encryptionID,
            "state": "delivered", "template_key": NSNull(), "body": NSNull(), "media_asset_id": NSNull(),
        ]
        let received: Row = ["letters": [readable, older], "next_before": NSNull()]
        let box: Row = ["waiting": [arrived], "received": received, "sent": ["letters": [mineOld]]]
        let live = try #require(Wire.live("letters:get_letters", box, bob) as? Row)
        let http = try #require(Wire.response("letters:get_letters", box, bob) as? Row)
        #expect(NSDictionary(dictionary: http).isEqual(to: live))
        let page = try #require((live["received"] as? Row)?["letters"] as? [Row])
        #expect(page.first?["body"] as? String == "Still here")
        #expect(page.first?["template_key"] as? String == "birthday")
        let content = ["template_key", "body", "media_asset_id"]
        Self.expectPlaceholder(page.last, empty: content)
        Self.expectPlaceholder(((live["sent"] as? Row)?["letters"] as? [Row])?.first, empty: content)
        #expect((live["waiting"] as? NSArray)?.isEqual(to: [arrived]) == true)
        let opened = try #require(Wire.response("letters:open_letter", older, bob) as? Row)
        Self.expectPlaceholder(opened, empty: content)
        let more = try #require(Wire.response("letters:get_older_letters", received, bob) as? Row)
        #expect(NSDictionary(dictionary: more).isEqual(to: try #require(live["received"] as? Row)))
    }

    @Test func aWithheldLetterReadsLikeAMissingKeyAndCannotCarryContent() throws {
        let fixture = try DailyProtectionRecoveryTests.Recovery()
        let client = fixture.recovered
        let missing = try fixture.letter("Before recovery", using: fixture.author)
        var withheld = missing
        withheld["content_revision"] = nil
        withheld["legacy_withheld"] = true
        for field in ["template_key", "body", "media_asset_id"] { withheld[field] = NSNull() }
        let older = "letters:get_older_letters"
        func read(_ row: Row) throws -> Row {
            let page = try #require(Wire.response(older, ["letters": [row]], client) as? Row)
            return try #require((page["letters"] as? [Row])?.first)
        }
        #expect(Self.without(try read(missing), ["content_revision"]).isEqual(to: try read(withheld)))
        let sealed = try fixture.letter("Readable", using: client)
        for forgery in Self.markerForgeries + [
            ["body": "plaintext"], ["body": try #require(sealed["body"])], ["template_key": "birthday"],
            ["media_asset_id": UUID().encryptionID], ["content_revision": UUID().encryptionID],
            ["state": "delivered"], ["recipient_user_id": withheld["author_user_id"] as Any],
        ] as [Row] {
            #expect(throws: ContentProtectionError.self, "\(forgery)") {
                try Wire.live(older, ["letters": [Self.changed(withheld, forgery), sealed]], client)
            }
        }
        var forged = sealed
        forged["body"] = try Self.forged(sealed["body"])
        #expect(throws: ContentProtectionError.invalidSignature) {
            try Wire.live(older, ["letters": [withheld, forged]], client)
        }
        let ownOld = Self.withheldLetter(from: fixture.pair.bob.id, to: fixture.pair.alice.id, state: "sealed")
        for route in ["letters:send_letter", "letters:edit_letter"] {
            #expect(throws: ContentProtectionError.wrongContext) { try Wire.response(route, ownOld, client) }
        }
    }

    @Test func aWithheldFirstDayDraftReadsLikeAMissingKey() throws {
        let fixture = try DailyProtectionRecoveryTests.Recovery()
        let version = UUID()
        let revision = UUID()
        let saved = try Wire.request("firstDay:save_first_day_answer", [
            "p_expected_owner_id": fixture.pair.bob.id.encryptionID, "p_client_operation_id": revision.encryptionID,
            "p_question_version_id": version.encryptionID, "p_text": "From the first day",
        ], fixture.original)
        let question: Row = [
            "answer_text": try #require(saved["p_text"]), "question_version_id": version.encryptionID,
            "answer_revision": revision.encryptionID, "prompt_en": "Earlier", "prompt_nb": "Tidligere",
        ]
        var withheld = question
        withheld["answer_revision"] = nil
        withheld["answer_text"] = NSNull()
        withheld["legacy_withheld"] = true
        let client = fixture.recovered
        func read(_ path: String, _ question: Row) throws -> Row {
            let source: Row = ["question": question, "drawing": NSNull()]
            let draft = try #require(Wire.live(path, source, client) as? Row)
            let http = try #require(Wire.response(path, source, client) as? Row)
            #expect(NSDictionary(dictionary: http).isEqual(to: draft))
            return try #require(draft["question"] as? Row)
        }
        for path in ["firstDay:get_first_day_draft", "firstDay:start_first_day_draft"] {
            #expect(Self.without(try read(path, question), ["answer_revision"]).isEqual(to: try read(path, withheld)))
            for forgery in Self.markerForgeries + [
                ["answer_text": "plaintext"], ["answer_text": try #require(saved["p_text"])],
                ["answer_revision": revision.encryptionID],
            ] as [Row] {
                #expect(throws: ContentProtectionError.self, "\(forgery)") {
                    try read(path, Self.changed(withheld, forgery))
                }
            }
        }
    }

    @Test func previewsShowAWithheldAnswerAsUnavailableBesideAReadableOne() throws {
        var fixture = try DailyProtectionRecoveryTests.Recovery()
        let client = fixture.recovered
        let round = UUID()
        let theirs = try fixture.answer(instance: round, using: fixture.author, text: "A shared moment")
        try fixture.release(theirs["text_body"])
        let missing = try fixture.answer(instance: round, using: fixture.original, text: "Before recovery")
        let withheld: Row = [
            "user_id": fixture.pair.bob.id.encryptionID, "legacy_withheld": true, "text": NSNull(),
            "selected_user_id": NSNull(), "has_photo": false, "has_voice": false,
        ]
        func read(_ own: Row) throws -> Row {
            let question: Row = [
                "instance_id": round.encryptionID, "own_answer": own, "partner_answer": try Self.summary(theirs),
            ]
            let moment: Row = ["kind": "question", "question": question]
            let old = try #require(Wire.live("lookBack:get_look_back", ["item": moment], client) as? Row)
            let recap = try #require(Wire.response("recap:get_recap_moments", [moment], client) as? [Row])
            #expect(NSArray(array: recap).isEqual(to: [try #require(old["item"])]))
            let answers = try #require((old["item"] as? Row)?["question"] as? Row)
            #expect((answers["partner_answer"] as? Row)?["text"] as? String == "A shared moment")
            return try #require(answers["own_answer"] as? Row)
        }
        let unavailable = try read(withheld)
        Self.expectPlaceholder(unavailable, empty: ["text", "selected_user_id"])
        let missingRead = try read(Self.summary(missing))
        #expect(Self.without(missingRead, ["answer_id", "answer_revision"]).isEqual(to: unavailable))
        for forgery in Self.markerForgeries + [
            ["text": "plaintext"], ["text": try #require(missing["text_body"])], ["has_photo": true],
            ["has_voice": 0], ["selected_user_id": fixture.pair.alice.id.encryptionID],
            ["answer_revision": try #require(missing["answer_revision"])], ["answer_id": "older"],
            ["user_id": fixture.pair.alice.id.encryptionID],
        ] as [Row] {
            #expect(throws: (any Error).self, "\(forgery)") { try read(Self.changed(withheld, forgery)) }
        }
        try favorites(fixture, missing: missing)
    }

    static func summary(_ answer: Row) throws -> Row {
        [
            "user_id": try #require(answer["answer_user_id"]), "answer_id": try #require(answer["answer_id"]),
            "answer_revision": try #require(answer["answer_revision"]), "text": try #require(answer["text_body"]),
            "selected_user_id": NSNull(), "has_photo": true, "has_voice": false,
        ]
    }

    private func favorites(_ fixture: DailyProtectionRecoveryTests.Recovery, missing: Row) throws {
        let author = try #require(missing["answer_user_id"])
        let labels: Row = ["option_a_en": "Yes", "option_a_nb": "Ja", "option_b_en": "No", "option_b_nb": "Nei"]
        let sealed: Row = [
            "author_user_id": author, "instance_id": try #require(missing["instance_id"]),
            "answer_revision": try #require(missing["answer_revision"]),
            "answer_text": try #require(missing["text_body"]),
            "selected_option": try #require(missing["selected_option"]),
            "option_labels": labels, "option_en": NSNull(), "option_nb": NSNull(), "media_kind": NSNull(),
            "selected_user_id": NSNull(), "prompt_en": "Earlier", "occurred_at": "2026-11-02T08:00:00.000Z",
        ]
        let withheld: Row = [
            "author_user_id": author, "answer_text": NSNull(), "option_en": NSNull(), "option_nb": NSNull(),
            "media_kind": NSNull(), "selected_user_id": NSNull(), "legacy_withheld": true,
            "prompt_en": "Earlier", "occurred_at": "2026-11-02T08:00:00.000Z",
        ]
        func read(_ summary: Row) throws -> Row {
            let target = try #require(missing["answer_id"])
            let item: Row = ["kind": "daily_answer", "target_id": target, "summary": summary]
            let value = try Wire.response("favorites:get_favorite_summaries", [item], fixture.recovered)
            let rows = try #require(value as? [Row])
            return try #require(rows.first?["summary"] as? Row)
        }
        let unavailable = try read(withheld)
        Self.expectPlaceholder(unavailable, empty: ["answer_text", "option_en", "option_nb", "media_kind"])
        #expect(Self.without(try read(sealed), ["answer_revision", "instance_id"]).isEqual(to: unavailable))
        let nullOption = try read(Self.changed(withheld, ["selected_option": NSNull()]))
        #expect(NSDictionary(dictionary: nullOption).isEqual(to: unavailable))
        for forgery in Self.markerForgeries + [
            ["answer_text": "plaintext"], ["selected_option": "a"], ["option_en": "Yes"], ["option_labels": labels],
            ["media_kind": "photo"], ["selected_user_id": author], ["instance_id": UUID().encryptionID],
            ["answer_revision": try #require(missing["answer_revision"])], ["answer_topic_id": UUID().encryptionID],
            ["author_user_id": UUID().encryptionID],
        ] as [Row] {
            #expect(throws: (any Error).self, "\(forgery)") { try read(Self.changed(withheld, forgery)) }
        }
    }
}
