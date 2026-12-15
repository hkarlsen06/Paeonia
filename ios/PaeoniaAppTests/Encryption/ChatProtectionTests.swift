import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

struct ChatProtectionTests {
    private typealias Row = [String: Any]
    private let first = "threads:create_couple_thread_with_message"
    private let send = "threads:send_thread_message"
    private let messages = "threads:get_thread_messages"

    private func protect(_ path: String, _ source: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        var arguments = source
        try ChatProtection.protect(path: path, arguments: &arguments, encryption: encryption)
        return arguments
    }

    private func reveal(_ path: String, _ source: Any, _ encryption: PaeoniaEncryption) throws -> Any {
        var value = source
        try ChatProtection.reveal(path: path, value: &value, encryption: encryption)
        return value
    }

    private func page(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        let response = try #require(try reveal(messages, ["messages": [row]], encryption) as? Row)
        return try #require((response["messages"] as? [Row])?.first)
    }

    @Test func waitingForAnEarlierMessageDoesNotHideOtherChatsOrAcceptItsOldContents() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let author = try alice.requireIdentity()
        let id = UUID().encryptionID
        let old: Row = [
            "message_id": id, "sender_user_id": author.userID.encryptionID,
            "legacy_withheld": true, "body": NSNull(), "media_asset_ids": [String](),
            "media": [Row](), "reactions": [Row]()
        ]
        let opened = try page(old, bob)
        #expect(opened["unreadable"] as? Bool == true)
        #expect(opened["legacy_withheld"] == nil)
        let overview: Row = [
            "couple_id": try #require(author.coupleID).encryptionID, "last_message_id": id,
            "last_message_sender_user_id": author.userID.encryptionID, "last_message_body": NSNull(),
            "legacy_withheld": true
        ]
        let result = try reveal("threads:get_conversation_threads", [overview], bob)
        #expect((result as? [Row])?.first?["last_message_unreadable"] as? Bool == true)
        var changed = old
        changed["body"] = "Older text must not reach the cache"
        #expect(throws: (any Error).self) { try page(changed, bob) }
        changed = old
        changed["media_asset_ids"] = [UUID().encryptionID]
        #expect(throws: (any Error).self) { try page(changed, bob) }
    }

    @Test func twoPhonesReadAnIdenticalRetryAndRejectSubstitution() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let author = try alice.requireIdentity()
        let couple = try #require(author.coupleID)
        let id = UUID()
        let marker = "chat-🌺-\(UUID())"
        let input = [
            "p_couple_id": couple.uuidString, "p_body": "  \(marker)  ", "p_client_operation_id": id.uuidString,
        ]
        let retry = try protect(first, input, alice)
        let wire = try #require(retry["p_body"] as? String)
        let proof = try #require(retry["p_message_auth"] as? String)
        #expect(!wire.contains(marker))
        #expect(try protect(first, input, alice) as? [String: String] == retry as? [String: String])
        let route = "couple:" + couple.encryptionID
        let digest = ChatPlacementFixture.object(route: route, id: id.encryptionID, wire: wire)
        let routeBinding = ContentBinding("thread_send", object: digest, revision: id.encryptionID)
        #expect(try bob.openText(proof, for: routeBinding) == "1")
        let row: Row = [
            "message_id": id.uuidString, "sender_user_id": author.userID.uuidString,
            "message_auth": ChatPlacementFixture.projection(proof, route: route, wire: wire),
            "body": wire, "body_revision": id.uuidString, "media": [], "reactions": [],
        ]
        #expect(try page(row, bob)["body"] as? String == marker)
        for field in ["message_id", "sender_user_id", "body_revision", "body"] {
            var changed = row
            changed[field] = UUID().uuidString
            #expect(throws: (any Error).self) { try page(changed, bob) }
        }
        #expect(throws: (any Error).self) { try page(row, EncryptionFixture.makePair().alice) }
        var changed = input
        changed["p_body"] = marker + "edited"
        #expect(throws: ContentProtectionError.conflictingRevision) { try protect(first, changed, alice) }
        alice.lock()
        #expect(throws: ContentProtectionError.locked) { try protect(first, input, alice) }
        #expect(throws: ContentProtectionError.locked) { try page(row, alice) }
    }

    @Test func editsSignThePreviousRevisionAndTheSummaryAuthenticatesTheNewOne() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let identity = try alice.requireIdentity()
        let object = UUID(), revision = UUID(), previous = UUID()
        let args = [
            "p_message_id": object.uuidString, "p_body_revision": revision.uuidString,
            "p_expected_revision": previous.uuidString, "p_body": "Second version",
        ]
        let encrypted = try protect("threads:edit_thread_message", args, alice)
        let wire = try #require(encrypted["p_body"] as? String)
        let hash = SHA256.hash(data: Data(wire.utf8)).paeoniaHexString
        let objectHash = [object.encryptionID, previous.encryptionID, hash].joined(separator: ":")
        let proof = try #require(encrypted["p_message_auth"] as? String)
        let binding = ContentBinding("thread_edit", object: objectHash, revision: revision.encryptionID)
        #expect(try bob.openText(proof, for: binding, author: identity.userID) == "1")
        let route = "couple:" + (try #require(identity.coupleID)).encryptionID
        let initial = try protect(first, [
            "p_couple_id": try #require(identity.coupleID).encryptionID, "p_body": "First version",
            "p_client_operation_id": object.encryptionID,
        ], alice)
        let summary: Row = [
            "kind": "couple", "thread_id": UUID().encryptionID,
            "last_message_auth": ChatPlacementFixture.projection(
                try #require(initial["p_message_auth"] as? String), route: route,
                wire: try #require(initial["p_body"] as? String)
            ),
            "couple_id": try #require(identity.coupleID).uuidString, "last_message_id": object.uuidString,
            "last_message_sender_user_id": identity.userID.uuidString, "last_message_body": wire,
            "last_message_body_revision": revision.uuidString,
        ]
        let readable = try #require(try reveal("threads:get_conversation_threads", [summary], bob) as? [Row])
        #expect(readable.first?["last_message_body"] as? String == "Second version")
        var changed = summary
        changed["last_message_body_revision"] = previous.uuidString
        #expect(throws: (any Error).self) { try reveal("threads:get_conversation_threads", [changed], bob) }
    }
}

extension ChatProtectionTests {
    @Test func allRoutesSelectTheSameBodyFormatAndSignIndependentDestinations() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let identity = try alice.requireIdentity()
        let coupleID = try #require(identity.coupleID).encryptionID
        let item = UUID().encryptionID
        let routes = [
            (first, "p_couple_id", coupleID, "couple"),
            ("threads:create_daily_question_thread_with_message", "p_question_id", item, "daily"),
            ("threads:create_story_thread_with_message", "p_story_id", item, "story"),
            ("threads:create_memory_thread_with_message", "p_memory_id", item, "memory"),
            ("threads:create_game_thread_with_message", "p_game_kind", "connect_four", "game"),
            ("calls:decline_call", "p_call_id", item, "call"),
            (send, "p_thread_id", item, "thread"),
        ]
        for (path, arg, value, prefix) in routes {
            #expect(ChatProtection.handles(path))
            let revision = UUID().encryptionID
            let field = prefix == "call" ? "p_reply" : "p_body"
            let text = "p1.this is still user text"
            let input: Row = [arg: value, "p_client_operation_id": revision, field: text]
            let request = try protect(path, input, alice)
            let wire = try #require(request[field] as? String)
            let body = ContentBinding("thread_body", object: revision, revision: revision)
            #expect(try bob.openText(wire, for: body, author: identity.userID) == text)
            let digest = ChatPlacementFixture.object(route: prefix + ":" + value, id: revision, wire: wire)
            let proof = try #require(request["p_message_auth"] as? String)
            let binding = ContentBinding("thread_send", object: digest, revision: revision)
            #expect(try bob.openText(proof, for: binding, author: identity.userID) == "1")
        }
        let noReply = ["p_call_id": item]
        alice.lock()
        #expect(try protect("calls:decline_call", noReply, alice) as? [String: String] == noReply)
    }

    @Test func boardRepliesAndViewOnceMediaSignTheExactRoutingFields() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let identity = try alice.requireIdentity()
        let coupleID = try #require(identity.coupleID).encryptionID
        let thread = UUID().encryptionID, photo = UUID().encryptionID, message = UUID().encryptionID
        let operation = UUID().encryptionID
        var input: Row = [
            "p_thread_id": thread, "p_body": "Caption", "p_client_operation_id": operation,
            "p_media_asset_ids": [photo], "p_attachment_message_id": message,
            "p_reply_to_game_result_source": ["kind": "ludo", "couple_id": coupleID, "game_number": 7] as Row,
        ]
        let request = try protect(send, input, alice)
        #expect(request["p_attachment_message_id"] == nil)
        let wire = try #require(request["p_body"] as? String)
        let binding = ContentBinding("thread_body", object: message, revision: operation)
        #expect(try bob.openText(wire, for: binding, author: identity.userID) == "Caption")
        let proof = try #require(request["p_message_auth"] as? String)
        let digest = ChatPlacementFixture.object(
            route: "thread:" + thread, id: message, wire: wire, links: "game:ludo:\(coupleID):7|\(photo)|0"
        )
        let auth = ContentBinding("thread_send", object: digest, revision: operation)
        #expect(try bob.openText(proof, for: auth, author: identity.userID) == "1")
        input["p_view_once"] = true
        #expect(throws: (any Error).self) { try protect(send, input, alice) }
        input["p_body"] = ""
        input["p_client_operation_id"] = UUID().encryptionID
        input.removeValue(forKey: "p_reply_to_game_result_source")
        let photoRequest = try protect(send, input, alice)
        #expect(photoRequest["p_body"] is NSNull)
        #expect(photoRequest["p_message_auth"] is String)
    }

    @Test func privateReactionsOpenOnlyForTheirTargetAndAuthorAndRemovalIsSigned() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let author = try alice.requireIdentity()
        let target = UUID().encryptionID, emoji = "👩‍👩‍👦"
        for kind in ["story", "daily_answer", "thread_message"] {
            let revision = UUID().encryptionID
            let input: Row = [
                "p_kind": kind, "p_target_id": target, "p_emoji": emoji,
                "p_operation": ["p_client_operation_id": revision],
            ]
            let sealed = try protect("reactions:set_reaction", input, alice)
            let wire = try #require(sealed["p_emoji"] as? String)
            #expect(!wire.contains(emoji))
            let common: Row = ["user_id": author.userID.encryptionID, "emoji": wire, "emoji_revision": revision]
            if kind == "thread_message" {
                var row: Row = [
                    "sender_user_id": try bob.requireIdentity().userID.encryptionID,
                    "message_id": target, "body": NSNull(), "media": [], "reactions": [common],
                ]
                let result = try page(row, bob)
                #expect((result["reactions"] as? [Row])?.first?["emoji"] as? String == emoji)
                row["message_id"] = UUID().encryptionID
                #expect(throws: (any Error).self) { try page(row, bob) }
            } else {
                let path = kind == "story" ? "reactions:get_reactions" : "dailyQuestionChat:get_daily_question_chat"
                var reaction = common
                reaction[kind == "story" ? "target_id" : "answer_id"] = target
                reaction["target_kind"] = kind
                let page: Row = ["couple_id": try #require(author.coupleID).encryptionID, "reactions": [reaction]]
                let readable = try #require(try reveal(path, page, bob) as? Row)
                #expect((readable["reactions"] as? [Row])?.first?["emoji"] as? String == emoji)
            }
            var removal = input
            let next = UUID().encryptionID
            removal["p_emoji"] = NSNull()
            removal["p_operation"] = ["p_client_operation_id": next]
            let deleted = try protect("reactions:set_reaction", removal, alice)
            let proof = try #require(deleted["p_emoji"] as? String)
            let binding = ContentBinding("reaction", object: kind + ":" + target, revision: next)
            #expect(try bob.openText(proof, for: binding, author: author.userID).isEmpty)
        }
    }

    @Test func boundedClientValidationRejectsBadTextAndMultipleReactions() throws {
        let (alice, _) = try EncryptionFixture.makePair()
        var input: Row = [
            "p_thread_id": UUID().encryptionID, "p_client_operation_id": UUID().encryptionID,
            "p_body": String(repeating: "🌺", count: 4_000),
        ]
        _ = try protect(send, input, alice)
        for invalid in ["  ", String(repeating: "🌺", count: 4_001)] {
            input["p_body"] = invalid
            #expect(throws: ContentProtectionError.malformed) { try protect(send, input, alice) }
        }
        for emoji in ["🇳🇴", "❤️", "👍🏽", "🫶", "©️", "🏳️‍🌈", "❤️❤️", "bad", "", "1"] {
            let input: Row = [
                "p_kind": "story", "p_target_id": UUID().encryptionID, "p_emoji": emoji,
                "p_operation": ["p_client_operation_id": UUID().encryptionID],
            ]
            if ["❤️❤️", "bad", "", "1"].contains(emoji) {
                #expect(throws: ContentProtectionError.malformed) {
                    try protect("reactions:set_reaction", input, alice)
                }
            } else {
                _ = try protect("reactions:set_reaction", input, alice)
            }
        }
    }
}

extension ChatProtectionTests {
    private func attachmentRow(
        _ item: MediaFileIdentity, bytes: Data, metadata: EncryptedMediaMetadata, encryption: PaeoniaEncryption
    ) throws -> Row {
        let upload = try EncryptedMedia.seal(
            bytes, metadata: metadata, item: item, audience: .gated, encryption: encryption
        )
        let alt = try MediaDescriptionProtection.seal(
            "Transcript or caption", object: item.id, revision: item.reserveOperationID, encryption: encryption
        )
        let ref = try JSONSerialization.jsonObject(with: JSONEncoder().encode(upload.reference))
        return [
            "media_asset_id": item.id.encryptionID, "media_type": item.mediaType, "accessibility_text": alt,
            "encrypted_media": ref, "mime_type": "application/octet-stream", "width": 123_456,
        ]
    }

    @Test func aChatPageAuthenticatesItsMediaMetadataAndDoesNotCacheTheEncryptedDescriptor() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let sender = try alice.requireIdentity().userID
        let parent = UUID()
        let picture = try #require(Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=="))
        let voice = Data([0, 0, 0, 16] + Array("ftypM4A ".utf8) + [0, 0, 0, 0])
        for (bytes, metadata, type, purpose) in [
            (picture, EncryptedMediaMetadata(mimeType: "image/gif", fileExtension: "gif", width: 1, height: 1),
             "image", "thread_media"),
            (voice, EncryptedMediaMetadata(mimeType: "audio/mp4", fileExtension: "m4a", durationMs: 1_230),
             "voice", "voice_note"),
        ] {
            let item = MediaFileIdentity(
                id: UUID(), ownerUserID: sender, parentID: parent,
                reserveOperationID: UUID(), purpose: purpose, mediaType: type
            )
            try verifyAttachment(item, bytes: bytes, metadata: metadata, alice: alice, bob: bob)
        }
    }

    private func verifyAttachment(
        _ item: MediaFileIdentity, bytes: Data, metadata: EncryptedMediaMetadata,
        alice: PaeoniaEncryption, bob: PaeoniaEncryption
    ) throws {
        let parent = item.parentID
        let sender = item.ownerUserID
        var attachment = try attachmentRow(item, bytes: bytes, metadata: metadata, encryption: alice)
        let thread = UUID()
        var row: Row = [
            "thread_id": thread.encryptionID,
            "message_auth": try ChatPlacementFixture.mediaProof(
                from: alice, thread: thread, parent: parent, asset: item.id, once: false
            ),
            "message_id": parent.encryptionID, "sender_user_id": sender.encryptionID,
            "body": NSNull(), "media": [attachment], "reactions": [],
        ]
        let opened = try page(row, bob)
        let media = try #require((opened["media"] as? [Row])?.first)
        #expect(media["encrypted_media"] == nil)
        #expect(media["mime_type"] as? String == metadata.mimeType)
        #expect(media["width"] as? Int == metadata.width)
        #expect(media["duration_ms"] as? Int == metadata.durationMs)
        #expect(media["accessibility_text"] as? String == "Transcript or caption")
        row["message_id"] = UUID().encryptionID
        #expect(throws: ContentProtectionError.wrongContext) { try page(row, bob) }
        row["message_id"] = parent.encryptionID
        attachment["accessibility_text"] = "cleartext"
        row["media"] = [attachment]
        #expect(throws: (any Error).self) { try page(row, bob) }
        row["view_once"] = "unopened"
        #expect(throws: ContentProtectionError.wrongContext) { try page(row, bob) }
        attachment["accessibility_text"] = NSNull()
        attachment.removeValue(forKey: "encrypted_media")
        row["media"] = [attachment]
        #expect(throws: ContentProtectionError.wrongContext) { try page(row, bob) }
        row["message_auth"] = try ChatPlacementFixture.mediaProof(
            from: alice, thread: thread, parent: parent, asset: item.id, once: true
        )
        _ = try page(row, bob)
    }
}

extension ChatProtectionTests {
    @Test func HTTPAndLiveSubscriptionsRejectTheSameDowngradesBeforeDecoding() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let author = try alice.requireIdentity().userID
        let id = UUID().encryptionID, threadID = UUID().encryptionID
        let marker = "wire-test-\(UUID())"
        let input: Row = ["p_thread_id": threadID, "p_body": marker, "p_client_operation_id": id]
        let request = try JSONSerialization.data(withJSONObject: ["args": input, "path": send] as Row)
        let protected = try ContentWire.request(request, path: send, encryption: alice)
        #expect(!protected.contains(Data(marker.utf8)))
        let envelope = try #require(JSONSerialization.jsonObject(with: protected) as? Row)
        let args = try #require(envelope["args"] as? Row)
        let wire = try #require(args["p_body"] as? String)
        var row: Row = [
            "sender_user_id": author.encryptionID, "message_id": id, "thread_id": threadID, "body_revision": id,
            "body": wire, "media": [], "reactions": [],
            "message_auth": ChatPlacementFixture.projection(
                try #require(args["p_message_auth"] as? String), route: "thread:" + threadID, wire: wire
            ),
        ]
        for path in [messages, "gameConversations:get_game_chat_timeline"] {
            let page = ["messages": [row]]
            let httpData = try JSONSerialization.data(withJSONObject: ["value": page, "status": "success"] as Row)
            let liveData = try JSONSerialization.data(withJSONObject: page)
            let http = try ContentWire.response(httpData, path: path, encryption: bob)
            let live = try ContentWire.live(liveData, path: path, encryption: bob)
            #expect(http.contains(Data(marker.utf8)))
            #expect(live.contains(Data(marker.utf8)))
        }
        row["body"] = marker
        let page = ["messages": [row]]
        let liveData = try JSONSerialization.data(withJSONObject: page)
        let httpData = try JSONSerialization.data(withJSONObject: ["value": page, "status": "success"] as Row)
        #expect(throws: (any Error).self) { try ContentWire.response(httpData, path: messages, encryption: bob) }
        #expect(throws: (any Error).self) { try ContentWire.live(liveData, path: messages, encryption: bob) }
    }
}
