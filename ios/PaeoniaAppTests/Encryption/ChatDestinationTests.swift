import Foundation
import Testing
@testable import PaeoniaApp

nonisolated struct ChatDestinationTests {
    typealias Fixture = ChatRecoveryTests.Fixture
    typealias Row = ChatRecoveryTests.Row

    @Test func aValidMessageFromABoundThreadCannotPopulateAnotherOpenChat() throws {
        let fixture = try Fixture()
        let operation = UUID()
        let row = try fixture.message("New", from: fixture.phone, id: operation)
        let page = try decoded(row, fixture)
        let read = try page.checkedPage(threadID: fixture.thread, subjectID: fixture.subject)
        #expect(read.messages.first?.clientOperationID == operation)
        #expect(throws: ContentProtectionError.wrongContext) {
            try page.checkedPage(threadID: UUID(), subjectID: fixture.subject)
        }
    }

    @Test func theFirstMessageCanOnlyPopulateItsSignedSubject() throws {
        let fixture = try Fixture()
        let target = fixture.subject.encryptionID
        let page = try decoded(opening(fixture, route: "story", target: target), fixture)
        let accepted = try page.checkedPage(threadID: fixture.thread, subjectID: fixture.subject)
        #expect(accepted.messages.first?.body == "Opener")
        #expect(throws: ContentProtectionError.wrongContext) {
            try page.checkedPage(threadID: fixture.thread, subjectID: UUID())
        }
    }

    @Test func oneGamesTimelineCannotUseAnOpeningFromAnotherGame() throws {
        let fixture = try Fixture()
        let message = try opening(fixture, route: "game", target: "piccante")
        let data = try fixture.live(ChatRecoveryTests.timeline, [
            "thread_id": fixture.thread.encryptionID, "messages": [message], "has_more": false, "results": []
        ] as Row)
        let page = try PaeoniaConvexClient.decoder.decode(GameChatTimelineRow.self, from: data)
        let accepted = try page.timeline(subject: .init(coupleID: fixture.pair.couple, kind: .piccante))
        #expect(accepted.messages.first?.body == "Opener")
        #expect(throws: ContentProtectionError.wrongContext) {
            try page.timeline(subject: .init(coupleID: fixture.pair.couple, kind: .mindMeld))
        }
    }

    private func decoded(_ row: Row, _ fixture: Fixture) throws -> ThreadMessagesPageRow {
        let data = try fixture.live(ChatRecoveryTests.messages, ["messages": [row], "has_more": false] as Row)
        return try PaeoniaConvexClient.decoder.decode(ThreadMessagesPageRow.self, from: data)
    }

    private func opening(_ fixture: Fixture, route: String, target: String) throws -> Row {
        let id = UUID().encryptionID
        var args: Row = ["p_body": "Opener", "p_client_operation_id": id]
        args[route == "game" ? "p_game_kind" : "p_story_id"] = target
        try ChatProtection.protect(
            path: "threads:create_\(route)_thread_with_message", arguments: &args, encryption: fixture.phone
        )
        let body = try #require(args["p_body"] as? String)
        return [
            "thread_id": fixture.thread.encryptionID, "message_id": id, "body": body,
            "sender_user_id": fixture.pair.bob.id.encryptionID, "body_revision": id,
            "created_at": "2026-12-14T00:00:00Z", "moderation_status": "visible", "media": [], "reactions": [],
            "message_auth": ChatPlacementFixture.projection(
                try #require(args["p_message_auth"] as? String), route: route + ":" + target, wire: body
            )
        ]
    }
}
