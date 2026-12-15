import Foundation

/// Keep these wire projections independent of the iOS chat cache. This
/// rehearsal uses the app's HTTP client and the running Convex functions.
nonisolated enum ChatProof {
    private struct Send: Encodable {
        let operation: SyncClientOperation
        let couple: UUID?
        let thread: UUID?
        let quote: UUID?
        let body: String

        enum CodingKeys: String, CodingKey {
            case couple = "p_couple_id"
            case thread = "p_thread_id"
            case quote = "p_reply_to_message_id"
            case body = "p_body"
            case media = "p_media_asset_ids"
        }

        func encode(to encoder: any Encoder) throws {
            try ClientOperationFields(operation).encode(to: encoder)
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encodeIfPresent(couple, forKey: .couple)
            try fields.encodeIfPresent(thread, forKey: .thread)
            try fields.encodeIfPresent(quote, forKey: .quote)
            try fields.encode(body, forKey: .body)
            try fields.encode([String](), forKey: .media)
        }
    }

    private struct Posted: Decodable, Equatable {
        let thread_id: UUID
        let message_id: UUID
    }

    private struct Request: Encodable {
        let p_thread_id: UUID
        let p_limit = 10
    }

    private struct Page: Decodable {
        let messages: [Message]

        struct Message: Decodable {
            let message_id: UUID
            let sender_user_id: UUID
            let body: String?
            let reply_to_message_id: UUID?
            let verified_operation_id: UUID?
        }
    }

    private struct Summary: Decodable {
        let thread_id: UUID
        let last_message_id: UUID?
        let last_message_body: String?
    }

    @MainActor static func run(_ first: Phone, _ second: Phone, marker: String) async throws {
        let sender = first.client
        let partner = second.client
        let identity = try sender.encryption.requireIdentity()
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let start = Send(operation: operation, couple: identity.coupleID, thread: nil, quote: nil, body: marker)
        let path = "threads:create_couple_thread_with_message"
        let sent: [Posted] = try await sender.mutation(path, args: start)
        let retry: [Posted] = try await sender.mutation(path, args: start)
        guard sent.count == 1, sent == retry, let original = sent.first, original.message_id == operation.id else {
            throw Proof.Failure(check: "same message on retry")
        }
        let thread = original.thread_id
        let request = Request(p_thread_id: thread)
        let read = "threads:get_thread_messages"
        let before: Page = try await partner.query(read, args: request)
        guard let firstCopy = before.messages.first(where: { $0.message_id == operation.id }),
              firstCopy.body == marker, firstCopy.sender_user_id == identity.userID,
              firstCopy.verified_operation_id == nil else { throw Proof.Failure(check: "partner chat") }

        let reply = Send(
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 1), couple: nil,
            thread: thread, quote: original.message_id, body: "partner-" + marker
        )
        let replies: [Posted] = try await partner.mutation("threads:send_thread_message", args: reply)
        guard replies.first?.message_id == reply.operation.id else { throw Proof.Failure(check: "quote") }
        let edit = [
            "p_message_id": operation.id.encryptionID, "p_expected_revision": operation.id.encryptionID,
            "p_body_revision": UUID().encryptionID, "p_body": "edited-" + marker,
        ]
        try await sender.mutation("threads:edit_thread_message", args: edit)
        let summaries: [Summary] = try await sender.query("threads:get_conversation_threads")
        guard let summary = summaries.first(where: { $0.thread_id == thread }),
              summary.last_message_id == reply.operation.id, summary.last_message_body == reply.body else {
            throw Proof.Failure(check: "signed chat preview")
        }
        for client in [sender, partner] {
            let owner = try client.encryption.requireIdentity().userID
            let page: Page = try await client.query(read, args: request)
            guard let initial = page.messages.first(where: { $0.message_id == operation.id }),
                  let quote = page.messages.first(where: { $0.message_id == reply.operation.id }),
                  initial.body == edit["p_body"], quote.body == reply.body,
                  quote.reply_to_message_id == operation.id, initial.sender_user_id != quote.sender_user_id,
                  initial.verified_operation_id == (initial.sender_user_id == owner ? operation.id : nil),
                  quote.verified_operation_id == (quote.sender_user_id == owner ? reply.operation.id : nil)
            else { throw Proof.Failure(check: "verified original and reply") }
        }
        print("Both readers verified edit, quoted reply and owner operation. One opening message after retry")
    }
}
