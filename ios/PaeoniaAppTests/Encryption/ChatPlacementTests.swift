import Foundation
import Testing
@testable import PaeoniaApp

nonisolated struct ChatPlacementTests {
    typealias Row = [String: Any]
    typealias Wire = ChatRecoveryTests

    @Test func anUnimportableViewOncePhotoStaysClosedAndDoesNotBlockTheNextMessage() throws {
        let fixture = try Wire.Fixture()
        let asset = UUID().encryptionID
        var item: Row = [
            "media_asset_id": asset, "media_type": "image", "mime_type": NSNull(), "accessibility_text": NSNull(),
            "width": NSNull(), "height": NSNull(), "duration_ms": NSNull(),
        ]
        var legacy: Row = [
            "message_id": UUID().encryptionID, "sender_user_id": fixture.pair.alice.id.encryptionID,
            "body": NSNull(), "media": [item], "media_asset_ids": [asset], "reactions": [Row](),
            "view_once": "unopened", "legacy_withheld": true,
        ]
        let other = try fixture.message("Still here", from: fixture.phone)
        let decoded = try fixture.page(Wire.messages, [legacy, other])
        #expect(decoded.first?["unreadable"] as? Bool == true)
        #expect((decoded.first?["media"] as? [Row])?.isEmpty == true)
        #expect((decoded.first?["media_asset_ids"] as? [String])?.isEmpty == true)
        #expect(decoded.last?["body"] as? String == "Still here")
        item["accessibility_text"] = "untrusted"
        legacy["media"] = [item]
        #expect(throws: ContentProtectionError.wrongContext) { try fixture.page(Wire.messages, [legacy]) }
    }

    @Test func sendProofCannotMoveToAnotherChatOrBecomeAQuote() throws {
        let fixture = try Wire.Fixture()
        try fixture.install(shared: true)
        let original = try fixture.message("Signed", from: fixture.old)
        let auth = try #require(original["message_auth"] as? [String: String])
        let thread = UUID().encryptionID
        let claim = auth.merging(["route": "thread:" + thread], uniquingKeysWith: { _, changed in changed })
        let changes: [Row] = [
            ["message_auth": NSNull()], ["thread_id": thread], ["thread_id": thread, "message_auth": claim],
            ["reply_to_message_id": UUID().encryptionID], ["reply_to_answer_id": UUID().encryptionID],
            ["reply_to_game_result_source": ["kind": "mind_meld", "id": UUID().encryptionID]],
            ["media_states": [["media_asset_id": UUID().encryptionID]]], ["view_once": "unopened"],
        ]
        for path in [Wire.messages, Wire.timeline] {
            for change in changes {
                let moved = original.merging(change, uniquingKeysWith: { _, changed in changed })
                #expect(throws: (any Error).self) { try fixture.page(path, [moved]) }
                #expect(throws: (any Error).self) { try fixture.live(path, ["messages": [moved]]) }
            }
        }
        var stripped = original
        stripped["message_auth"] = nil
        #expect(throws: ContentProtectionError.wrongContext) { try fixture.page(Wire.messages, [stripped]) }
        var summary = try fixture.summary(original)
        summary["thread_id"] = thread
        #expect(throws: ContentProtectionError.wrongContext) { try fixture.live(Wire.summaries, [summary]) }
    }

    @Test func onlyTheSendersVerifiedOperationCanCompleteLocalWork() throws {
        let fixture = try Wire.Fixture()
        try fixture.install(shared: true)
        for writer in [fixture.phone, fixture.old] {
            let own = writer === fixture.phone
            let operation = UUID()
            var row = try fixture.message("Reply", from: writer, id: operation)
            row["verified_operation_id"] = UUID().encryptionID
            row["verified_route"] = "couple:" + fixture.pair.couple.encryptionID
            let output = try #require(fixture.page(Wire.messages, [row]).first)
            #expect(output["verified_operation_id"] as? String == (own ? operation.encryptionID : nil))
            #expect(output["verified_route"] as? String == "thread:" + fixture.thread.encryptionID)
            #expect(output["message_auth"] == nil)
        }
    }

    @Test func movingAnOpeningMessageInTheChatListFailsForEverySubject() throws {
        let fixture = try Wire.Fixture()
        let sender = fixture.phone
        let identity = try sender.requireIdentity()
        let item = UUID().encryptionID
        let kinds = [
            ("daily_question", "daily", "question_id", "daily_question_id", item),
            ("story", "story", "story_id", "story_id", item),
            ("memory", "memory", "memory_id", "memory_id", item),
            ("game", "game", "game_kind", "game_kind", "piccante"),
        ]
        for (kind, route, argument, field, target) in kinds {
            let operation = UUID().encryptionID
            var args: Row = [
                "p_client_operation_id": operation, "p_body": "Opening", "p_" + argument: target,
            ]
            try ChatProtection.protect(
                path: "threads:create_\(kind)_thread_with_message", arguments: &args, encryption: sender
            )
            let body = try #require(args["p_body"] as? String)
            var row: Row = [
                "kind": kind, "couple_id": fixture.pair.couple.encryptionID, field: target,
                "thread_id": fixture.thread.encryptionID, "last_message_id": operation, "last_message_body": body,
                "last_message_body_revision": operation, "last_message_sender_user_id": identity.userID.encryptionID,
                "last_message_auth": ChatPlacementFixture.projection(
                    try #require(args["p_message_auth"] as? String), route: route + ":" + target, wire: body
                ),
            ]
            _ = try fixture.live(Wire.summaries, [row])
            row[field] = UUID().encryptionID
            #expect(throws: ContentProtectionError.wrongContext) { try fixture.live(Wire.summaries, [row]) }
        }
    }

    @Test func hiddenMediaSlotsCannotBeReorderedOrDropped() throws {
        let fixture = try Wire.Fixture()
        let parent = UUID().encryptionID
        let first = UUID().encryptionID, last = UUID().encryptionID
        let operation = UUID().encryptionID
        var args: Row = [
            "p_media_asset_ids": [first, last], "p_attachment_message_id": parent, "p_body": "Caption",
            "p_client_operation_id": operation, "p_thread_id": fixture.thread.encryptionID,
        ]
        try ChatProtection.protect(path: "threads:send_thread_message", arguments: &args, encryption: fixture.phone)
        let body = try #require(args["p_body"] as? String)
        let slots = [first, last].map { ["media_asset_id": $0] }
        var row: Row = [
            "thread_id": fixture.thread.encryptionID, "message_id": parent, "body": body, "body_revision": operation,
            "media": [Row](), "reactions": [Row](), "media_states": slots,
            "sender_user_id": fixture.pair.bob.id.encryptionID,
            "message_auth": ChatPlacementFixture.projection(
                try #require(args["p_message_auth"] as? String), route: "thread:" + fixture.thread.encryptionID,
                wire: body, links: "|" + first + "," + last + "|0"
            )
        ]
        let result = try #require(fixture.page(Wire.messages, [row]).first)
        #expect(result["body"] as? String == "Caption")
        #expect(result["verified_operation_id"] as? String == operation)
        row["media_states"] = Array(slots.reversed())
        #expect(throws: ContentProtectionError.wrongContext) { try fixture.page(Wire.messages, [row]) }
        row["media_states"] = [slots[0]]
        #expect(throws: ContentProtectionError.wrongContext) { try fixture.page(Wire.messages, [row]) }
    }
}
