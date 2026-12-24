import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct ChatRecoveryTests {
    typealias Row = [String: Any]
    static let messages = "threads:get_thread_messages"
    static let timeline = "gameConversations:get_game_chat_timeline"
    static let summaries = "threads:get_conversation_threads"

    struct Fixture {
        let pair = EncryptionFixture.Pair()
        let old = PaeoniaEncryption.inMemory()
        let phone = PaeoniaEncryption.inMemory()
        let thread = UUID()
        let subject = UUID()
        let fresh = EncryptionFixture.Member()
        let epoch = UUID()
        let newKey = SymmetricKey(size: .bits256)

        init() throws {
            old.install(pair.session(for: pair.alice))
            try install()
        }

        func install(shared: Bool = false, trustsOldSigner: Bool = true) throws {
            let earlier = pair.session(for: pair.bob)
            let freshSigner = VerifiedSigner(author: pair.bob.id, archive: fresh.archive, key: fresh.signing.publicKey)
            var signers = [fresh.device: freshSigner]
            if trustsOldSigner { signers[pair.alice.device] = pair.alice.signer }
            let identity = EncryptionIdentity(
                userID: pair.bob.id, deviceID: fresh.device, coupleID: pair.couple,
                partnerID: pair.alice.id, epochID: epoch
            )
            phone.install(EncryptionSession(
                identity: identity, archiveID: fresh.archive, archiveKey: fresh.key, signingKey: fresh.signing,
                archives: [fresh.archive: fresh.key], epochs: [epoch: newKey], signers: signers,
                released: shared ? [pair.epoch: try earlier.sharedKey(for: pair.epoch)] : [:], hasReplacedKeys: true
            ))
        }

        func message(
            _ body: String, from sender: PaeoniaEncryption, id: UUID = UUID(), asset: String? = nil
        ) throws -> Row {
            let user = try sender.requireIdentity().userID
            var args: Row = [
                "p_body": body, "p_client_operation_id": id.encryptionID, "p_thread_id": thread.encryptionID,
            ]
            if let asset {
                args["p_media_asset_ids"] = [asset]
                args["p_attachment_message_id"] = id.encryptionID
            }
            try ChatProtection.protect(path: "threads:send_thread_message", arguments: &args, encryption: sender)
            return [
                "message_id": id.encryptionID, "thread_id": thread.encryptionID, "sender_user_id": user.encryptionID,
                "created_at": user == pair.alice.id ? "2026-12-01T00:00:00Z" : "2026-12-02T00:00:00Z",
                "body_revision": id.encryptionID, "body": try #require(args["p_body"]),
                "message_auth": ChatPlacementFixture.projection(
                    try #require(args["p_message_auth"] as? String), route: "thread:" + thread.encryptionID,
                    wire: try #require(args["p_body"] as? String), links: "|" + (asset ?? "") + "|0"
                ),
                "media": [Row](), "reactions": [Row](), "moderation_status": "visible",
            ]
        }

        func summary(_ row: Row) throws -> Row {
            [
                "thread_id": thread.encryptionID, "kind": "daily_question", "daily_question_id": subject.encryptionID,
                "couple_id": pair.couple.encryptionID, "moderation_status": "visible",
                "created_at": "2026-11-30T00:00:00Z", "updated_at": try #require(row["created_at"]),
                "last_message_id": try #require(row["message_id"]), "last_message_at": try #require(row["created_at"]),
                "last_message_sender_user_id": try #require(row["sender_user_id"]),
                "last_message_body": try #require(row["body"]),
                "last_message_auth": try #require(row["message_auth"]),
                "last_message_body_revision": try #require(row["body_revision"]),
                "last_message_moderation_status": "visible", "available": true, "has_unread": false,
            ]
        }

        func live(_ path: String, _ rows: Any) throws -> Data {
            try ContentWire.live(JSONSerialization.data(withJSONObject: rows), path: path, encryption: phone)
        }

        func page(_ path: String, _ rows: [Row]) throws -> [Row] {
            let input: Row = ["messages": rows, "has_more": true, "next_before": "kept", "results": [Row]()]
            let envelope: Row = ["value": input, "status": "success"]
            let bytes = try ContentWire.response(
                JSONSerialization.data(withJSONObject: envelope), path: path, encryption: phone
            )
            let http = try #require(JSONSerialization.jsonObject(with: bytes) as? Row)
            let value = try #require(http["value"] as? Row)
            let output = try #require(JSONSerialization.jsonObject(with: live(path, input)) as? NSDictionary)
            #expect(output.isEqual(to: value))
            #expect(value["has_more"] as? Bool == true && value["next_before"] as? String == "kept")
            return try #require(value["messages"] as? [Row])
        }

        func attachment(_ parent: UUID) throws -> Row {
            let item = MediaFileIdentity(
                id: UUID(), ownerUserID: pair.alice.id, parentID: parent,
                reserveOperationID: UUID(), purpose: "thread_media", mediaType: "image"
            )
            let image = try #require(Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=="))
            let metadata = EncryptedMediaMetadata(mimeType: "image/gif", fileExtension: "gif", width: 1, height: 1)
            let sealed = try EncryptedMedia.seal(
                image, metadata: metadata, item: item, audience: .gated, encryption: old
            )
            let alt = try MediaDescriptionProtection.seal(
                "An earlier attachment", object: item.id, revision: item.reserveOperationID, encryption: old
            )
            return [
                "media_asset_id": item.id.encryptionID, "media_type": "image", "accessibility_text": alt,
                "encrypted_media": try JSONSerialization.jsonObject(with: JSONEncoder().encode(sealed.reference)),
            ]
        }

        func reaction(_ kind: String, target: UUID) throws -> Row {
            let operation = UUID()
            var input: Row = [
                "p_kind": kind, "p_target_id": target.encryptionID, "p_emoji": "🫶",
                "p_operation": ["p_client_operation_id": operation.encryptionID],
            ]
            try ChatProtection.protect(path: "reactions:set_reaction", arguments: &input, encryption: old)
            return [
                "user_id": pair.alice.id.encryptionID, "emoji": try #require(input["p_emoji"]),
                "emoji_revision": operation.encryptionID, "target_kind": kind, "target_id": target.encryptionID,
            ]
        }
    }

    @Test func unreadableHistoryPreservesLinkedPagesAndRecoversOnlyAfterApproval() throws {
        let fixture = try Fixture()
        let old = try fixture.message("Older history", from: fixture.old)
        let new = try fixture.message("Written after recovery", from: fixture.phone)
        for path in [Self.messages, Self.timeline] {
            let rows = try fixture.page(path, [old, new])
            try #require(rows.count == 2)
            #expect(rows[0]["message_id"] as? String == old["message_id"] as? String)
            #expect(rows[0]["unreadable"] as? Bool == true && rows[0]["body"] is NSNull)
            #expect(rows[1]["body"] as? String == "Written after recovery")
        }
        let summaries = try fixture.live(Self.summaries, [fixture.summary(old), fixture.summary(new)])
        let items = try #require(JSONSerialization.jsonObject(with: summaries) as? [Row])
        try #require(items.count == 2)
        #expect(items[0]["last_message_unreadable"] as? Bool == true && items[0]["last_message_body"] is NSNull)
        #expect(items[1]["last_message_body"] as? String == "Written after recovery")
        try fixture.install(shared: true)
        let recovered = try fixture.page(Self.messages, [old, new])
        #expect(recovered.first?["body"] as? String == "Older history")
        #expect(recovered.first?["unreadable"] == nil)
    }

    @Test func missingAttachmentGatesNeverHideCorruptOrUnboundSiblings() throws {
        let fixture = try Fixture()
        try fixture.install(shared: true)
        let parent = UUID()
        var attachment = try fixture.attachment(parent)
        var row = try fixture.message(
            "A caption", from: fixture.old, id: parent, asset: #require(attachment["media_asset_id"] as? String)
        )
        row["media"] = [attachment]
        row["media_asset_ids"] = [try #require(attachment["media_asset_id"])]
        let rows = try fixture.page(Self.messages, [row])
        let missing = try #require(rows.first)
        #expect(missing["unreadable"] as? Bool == true && missing["body"] is NSNull)
        #expect((missing["media"] as? [Row])?.isEmpty == true)
        #expect((missing["media_asset_ids"] as? [String])?.isEmpty == true)
        attachment["accessibility_text"] = "Plaintext"
        row["media"] = [attachment]
        #expect(throws: (any Error).self) { try fixture.page(Self.messages, [row]) }
        attachment["accessibility_text"] = NSNull()
        attachment["encrypted_media"] = nil
        row["media"] = [attachment]
        #expect(throws: (any Error).self) { try fixture.page(Self.messages, [row]) }
        row["media"] = [try fixture.attachment(UUID())]
        #expect(throws: ContentProtectionError.wrongContext) { try fixture.page(Self.messages, [row]) }
    }

    @Test func untrustedOrCorruptMessagesNeverBecomePlaceholders() throws {
        let fixture = try Fixture()
        var old = try fixture.message("Unavailable", from: fixture.old)
        try fixture.install(trustsOldSigner: false)
        #expect(throws: ContentProtectionError.unverified) { try fixture.page(Self.messages, [old]) }
        try fixture.install()
        let revision = old["body_revision"]
        old["body_revision"] = UUID().encryptionID
        #expect(throws: ContentProtectionError.wrongContext) { try fixture.page(Self.messages, [old]) }
        old["body_revision"] = revision
        old["unreadable"] = true
        #expect(throws: ContentProtectionError.wrongContext) { try fixture.page(Self.messages, [old]) }
        old["unreadable"] = nil
        old["reactions"] = [try fixture.reaction("thread_message", target: UUID())]
        #expect(throws: ContentProtectionError.wrongContext) { try fixture.page(Self.messages, [old]) }
        old["reactions"] = [["emoji": NSNull()]]
        #expect(throws: ContentProtectionError.malformed) { try fixture.page(Self.messages, [old]) }
        old["reactions"] = [Row]()
        let body = try #require(old["body"] as? String)
        let segments = body.split(separator: ".").map(String.init)
        let signature = try #require(segments.last)
        old["body"] = (segments.dropLast() + [(signature.first == "A" ? "B" : "A") + signature.dropFirst()])
            .joined(separator: ".")
        #expect(throws: ContentProtectionError.invalidSignature) { try fixture.page(Self.messages, [old]) }
        old["body"] = "Plaintext"
        #expect(throws: (any Error).self) { try fixture.page(Self.messages, [old]) }
        let signed = try fixture.message("Earlier", from: fixture.old)
        var preview = try fixture.summary(signed)
        preview["last_message_unreadable"] = true
        #expect(throws: ContentProtectionError.wrongContext) { try fixture.live(Self.summaries, [preview]) }
        fixture.phone.lock()
        #expect(throws: ContentProtectionError.locked) { try fixture.page(Self.messages, [signed]) }
    }

    @Test func unavailableReactionIsRemovedFromTheFeedAndDoesNotHideAReadableMessage() throws {
        let fixture = try Fixture()
        let target = UUID()
        let reaction = try fixture.reaction("thread_message", target: target)
        var row = try fixture.message("New", from: fixture.phone, id: target)
        row["reactions"] = [reaction]
        let messages = try fixture.page(Self.messages, [row])
        #expect(messages.first?["body"] as? String == "New")
        #expect((messages.first?["reactions"] as? [Row])?.isEmpty == true)
        let changes: Row = ["couple_id": fixture.pair.couple.encryptionID, "reactions": [reaction]]
        let data = try fixture.live("reactions:get_reactions", changes)
        let result = try #require(JSONSerialization.jsonObject(with: data) as? Row)
        let removed = try #require((result["reactions"] as? [Row])?.first)
        #expect(removed["emoji"] is NSNull && removed["target_id"] as? String == target.encryptionID)
        try fixture.install(shared: true)
        let latest = try fixture.page(Self.messages, [row])
        #expect((latest.first?["reactions"] as? [Row])?.first?["emoji"] as? String == "🫶")
    }
}
