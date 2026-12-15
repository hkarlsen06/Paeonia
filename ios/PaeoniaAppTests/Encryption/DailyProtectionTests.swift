import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

nonisolated struct DailyProtectionTests {
    typealias Row = [String: Any]
    static let submit = "daily:submit_daily_answer"
    static let submitTopic = "topics:submit_topic_answer"
    static let today = "daily:get_today_daily_challenge_snapshot"

    static func request(_ path: String, _ args: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        let source = try JSONSerialization.data(withJSONObject: ["path": path, "args": args])
        let bytes = try ContentWire.request(source, path: path, encryption: encryption)
        let sent = try #require(JSONSerialization.jsonObject(with: bytes) as? Row)
        return try #require(sent["args"] as? Row)
    }

    static func response(_ path: String, _ value: Any, _ encryption: PaeoniaEncryption) throws -> Any {
        let source = try JSONSerialization.data(withJSONObject: ["status": "success", "value": value])
        let bytes = try ContentWire.response(source, path: path, encryption: encryption)
        let result = try #require(JSONSerialization.jsonObject(with: bytes) as? Row)
        return try #require(result["value"])
    }

    static func live(_ path: String, _ value: Any, _ encryption: PaeoniaEncryption) throws -> Any {
        let source = try JSONSerialization.data(withJSONObject: value)
        let bytes = try ContentWire.live(source, path: path, encryption: encryption)
        return try JSONSerialization.jsonObject(with: bytes)
    }

    struct Answer {
        let author: UUID
        let instance: UUID
        let id = UUID()
        let operation = UUID()
        let topic: UUID?
        let content: Row

        init(_ encryption: PaeoniaEncryption, instance: UUID, topic: UUID? = nil, fields: Row) throws {
            author = try encryption.requireIdentity().userID
            self.instance = instance
            self.topic = topic
            let couple = try #require(encryption.requireIdentity().coupleID)
            var args: Row = [
                "p_instance_id": instance.uuidString, "p_client_operation_id": operation.uuidString,
                "p_payload": fields.merging([
                    "answer_id": id.uuidString, "expected_owner_id": author.uuidString,
                    "expected_couple_id": couple.uuidString,
                ]) { value, _ in value },
            ]
            args["p_question_id"] = topic?.uuidString
            let path = topic == nil ? submit : submitTopic
            let wire = try request(path, args, encryption)
            content = try #require(wire["p_payload"] as? Row)
            #expect(content["expected_owner_id"] == nil && content["expected_couple_id"] == nil)
            let retry = try request(path, args, encryption)
            #expect(NSDictionary(dictionary: wire).isEqual(to: retry))
        }

        func detail(own: Bool, visible: Bool = true) -> Row {
            var row: Row = [
                "instance_id": instance.uuidString, "answer_id": id.uuidString, "answer_user_id": author.uuidString,
                "is_own_answer": own, "can_view_answer": visible, "media_asset_ids": [String](),
            ]
            if visible {
                row["answer_revision"] = operation.uuidString
                row["answer_topic_id"] = topic?.uuidString
                row["text_body"] = content["text"] ?? NSNull()
                row["selected_user_id"] = content["partner_choice_user_id"] ?? NSNull()
                row["selected_option"] = content["option_choice"] ?? NSNull()
                row["media_accessibility_text"] = content["media_accessibility_text"] ?? NSNull()
                row["media_asset_ids"] = content["media_asset_ids"] ?? [String]()
            }
            return row
        }
    }

    @Test func signedAnswerOpensOnlyInItsRoundAfterBothAnswered() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let instance = UUID()
        let media = UUID()
        let partner = try bob.requireIdentity().userID
        let values: Row = [
            "text": "  The blue lantern in the kitchen  ", "partner_choice_user_id": partner.uuidString,
            "media_asset_ids": [media.uuidString], "media_accessibility_text": "Under the stairs",
        ]
        let first = try Answer(alice, instance: instance, fields: values)
        let second = try Answer(bob, instance: instance, fields: ["text": "Second answer"])
        let encoded = try JSONSerialization.data(withJSONObject: first.content)
        let body = try #require(String(data: encoded, encoding: .utf8))
        #expect(!body.localizedCaseInsensitiveContains(partner.uuidString))
        #expect(!body.contains("blue lantern") && !body.contains("Under the stairs"))
        let proof = try #require(first.content["media_proof"] as? String)
        let digest = SHA256.hash(data: Data(media.encryptionID.utf8)).paeoniaHexString
        #expect(try alice.inspect(proof).binding == ContentBinding(
            "daily_media", object: first.id.encryptionID + ":" + instance.encryptionID,
            revision: first.operation.encryptionID + ":" + digest, audience: .gated
        ))

        let rows = [first.detail(own: false), second.detail(own: true)]
        let page: Row = ["answer_details": rows]
        let liveValue = try #require(Self.live(Self.today, [page], bob) as? [Row])
        let opened = try #require(liveValue.first?["answer_details"] as? [Row])
        #expect(opened[0]["text_body"] as? String == "The blue lantern in the kitchen")
        #expect(opened[0]["media_accessibility_text"] as? String == "Under the stairs")
        #expect(opened[0]["selected_user_id"] as? String == partner.encryptionID)
        for path in [Self.today, "daily:get_daily_challenge_snapshot", "daily:start_daily_challenge_snapshot",
                     "daily:shuffle_daily_question_snapshot"] {
            let snapshot = try #require(Self.response(path, [page], bob) as? [Row])
            #expect(NSArray(array: snapshot).isEqual(to: liveValue))
        }
        let history = try #require(Self.response("daily:get_daily_answer_history_details", ["rows": rows], bob) as? Row)
        let chat: Row = ["answer_details": rows, "reactions": [Row]()]
        let thread = try #require(Self.live("dailyQuestionChat:get_daily_question_chat", chat, bob) as? Row)
        #expect((history["rows"] as? NSArray)?.isEqual(to: opened) == true)
        #expect((thread["answer_details"] as? NSArray)?.isEqual(to: opened) == true)

        try assertWithholding(first, rows: rows, reader: bob)
        bob.lock()
        #expect(throws: ContentProtectionError.locked) { _ = try Self.live(Self.today, [page], bob) }
    }

    private func assertWithholding(_ first: Answer, rows: [Row], reader bob: PaeoniaEncryption) throws {
        let hidden = first.detail(own: false, visible: false)
        _ = try Self.live(Self.today, [["answer_details": [hidden]]], bob)
        for altered in [
            ["answer_details": [rows[0]]],
            ["answer_details": [rows[0].merging(["can_view_answer": false]) { _, new in new }, rows[1]]],
            ["answer_details": [rows[0], rows[1].merging(["instance_id": UUID().uuidString]) { _, new in new }]],
            ["answer_details": [rows[0].merging(["answer_id": UUID().uuidString]) { _, new in new }, rows[1]]],
            ["answer_details": [rows[0].merging(["text_body": "downgrade"]) { _, new in new }, rows[1]]],
            ["answer_details": [rows[0].merging(["answer_revision": UUID().uuidString]) { _, new in new }, rows[1]]],
            ["answer_details": [hidden.merging(["selected_option": "a"]) { _, new in new }]],
        ] {
            #expect(throws: ContentProtectionError.self) { _ = try Self.live(Self.today, [altered], bob) }
        }
    }

    @Test func concurrentTopicProposalsBindToTheQuestionAndResolveFavoriteLabelsLocally() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let topic = UUID()
        let first = try Answer(alice, instance: UUID(), topic: topic, fields: ["option_choice": "b"])
        let second = try Answer(bob, instance: UUID(), topic: topic, fields: ["option_choice": "a"])
        let option = try #require(first.content["option_choice"] as? String)
        #expect(option.hasPrefix("p1.g."))
        var other = first.detail(own: false)
        other["instance_id"] = second.instance.uuidString
        let topicPage = ["answer_details": [other, second.detail(own: true)]]
        let result = try #require(Self.live("topics:get_topic", topicPage, bob) as? Row)
        let details = try #require(result["answer_details"] as? [Row])
        #expect(details.compactMap { $0["selected_option"] as? String } == ["b", "a"])

        var summary: Row = [
            "author_user_id": first.author.uuidString, "instance_id": second.instance.uuidString,
            "answer_topic_id": topic.uuidString,
            "answer_revision": first.operation.uuidString, "selected_option": option,
            "option_en": NSNull(), "option_nb": NSNull(),
            "option_labels": ["option_a_en": "Yes", "option_b_en": "No", "option_a_nb": "Ja", "option_b_nb": "Nei"],
        ]
        func summaries() throws -> [Row] {
            let item: Row = ["kind": "daily_answer", "target_id": first.id.uuidString, "summary": summary]
            return try #require(Self.response("favorites:get_favorite_summaries", [item], bob) as? [Row])
        }
        let preview = try #require(summaries().first?["summary"] as? Row)
        #expect(preview["option_en"] as? String == "No")
        #expect(preview["option_nb"] as? String == "Nei")
        summary["answer_topic_id"] = UUID().uuidString
        #expect(throws: ContentProtectionError.wrongContext) { _ = try summaries() }
    }

    @Test func summariesAuthenticateBeforeExcerpting() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let instance = UUID()
        let long = String(repeating: "🌸", count: 2_000)
        let first = try Answer(alice, instance: instance, fields: ["text": long])
        let second = try Answer(bob, instance: instance, fields: ["partner_choice_user_id": first.author.uuidString])
        func summary(_ answer: Answer) -> Row {
            [
                "user_id": answer.author.uuidString, "answer_id": answer.id.uuidString,
                "answer_revision": answer.operation.uuidString, "text": answer.content["text"] ?? NSNull(),
                "selected_user_id": answer.content["partner_choice_user_id"] ?? NSNull(),
            ]
        }
        let question: Row = [
            "instance_id": instance.uuidString, "own_answer": summary(second), "partner_answer": summary(first),
        ]
        let item: Row = ["kind": "question", "question": question]
        let lookBack = try #require(Self.live("lookBack:get_look_back", ["item": item], bob) as? Row)
        let opened = try #require(lookBack["item"] as? Row)
        let recap = try #require(Self.response("recap:get_recap_moments", [item], bob) as? [Row])
        #expect(NSArray(array: recap).isEqual(to: [opened]))
        let answers = try #require(opened["question"] as? Row)
        #expect((answers["partner_answer"] as? Row)?["text"] as? String == String(long.prefix(200)))
        #expect((answers["own_answer"] as? Row)?["selected_user_id"] as? String == first.author.encryptionID)
    }

    @Test func invalidAnswersNeverReachTheTransport() throws {
        let alice = try EncryptionFixture.makePair().alice
        for invalid: Row in [
            ["text": "draft", "expected_owner_id": UUID().uuidString],
            ["text": "draft", "expected_couple_id": UUID().uuidString],
            ["unknown": "spare cleartext"], ["text": String(repeating: "🌸", count: 2_001)], ["option_choice": "c"],
            ["partner_choice_user_id": UUID().uuidString], ["media_accessibility_text": "missing photo"], [:],
        ] {
            #expect(throws: ContentProtectionError.self) { _ = try Answer(alice, instance: UUID(), fields: invalid) }
        }
    }
}
