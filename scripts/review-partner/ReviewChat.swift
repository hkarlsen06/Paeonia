import Foundation

struct ReviewChat {
    private let model: ReviewIntents
    private let file: URL

    init(assets: URL, root: URL) throws {
        model = try ReviewIntents(assets: assets)
        file = root.appending(path: "reply")
    }

    nonisolated struct Message: Encodable {
        let operation: SyncClientOperation
        let body: String
        var couple: UUID?
        var thread: UUID?
        var reply: UUID?

        enum CodingKeys: String, CodingKey {
            case couple = "p_couple_id", thread = "p_thread_id", body = "p_body"
            case reply = "p_reply_to_message_id", media = "p_media_asset_ids"
        }

        func encode(to encoder: any Encoder) throws {
            try ClientOperationFields(operation).encode(to: encoder)
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encodeIfPresent(couple, forKey: .couple)
            try values.encodeIfPresent(thread, forKey: .thread)
            try values.encodeIfPresent(reply, forKey: .reply)
            try values.encode(body, forKey: .body)
            try values.encode([String](), forKey: .media)
        }
    }

    nonisolated struct Thread: Decodable {
        let id: UUID
        let kind: String
        let sender: UUID?
        let message: UUID?
        let text: String?
        let available: Bool

        enum CodingKeys: String, CodingKey {
            case kind, available, id = "thread_id", sender = "last_message_sender_user_id"
            case message = "last_message_id", text = "last_message_body"
        }
    }

    static func latest(_ client: PaeoniaConvexClient) async throws -> Thread? {
        let threads: [Thread] = try await client.query("threads:get_conversation_threads")
        return threads.first { $0.kind == "couple" && $0.available }
    }

    static func greet(_ client: PaeoniaConvexClient, couple: UUID, operation: SyncClientOperation) async throws {
        let message = Message(
            operation: operation,
            body: "Hi, I’m Alex, your automated test partner. Please use fictional details. "
                + "Want to play Four in a Row? You can ask me for a hint.",
            couple: couple
        )
        try await client.mutation("threads:create_couple_thread_with_message", args: message)
    }

    // Save only the selected answer and a retry identity. Never save the received plaintext.
    private struct Response: Codable {
        let incoming: UUID
        let operation: SyncClientOperation
        let topic: ReviewIntent
        let answer: String
        var delivered = false
    }

    func respond(_ client: PaeoniaConvexClient, reviewer: UUID, game: ConnectFourBoard?) async throws {
        guard let last = try await Self.latest(client), last.sender == reviewer,
              let id = last.message, let text = last.text, !text.isEmpty else { return }
        var response = try decision(id, text: text, game: game)
        guard !response.delivered else { return }
        try await client.mutation("chatPresence:mark_thread_read", args: [
            "p_thread_id": last.id.encryptionID, "p_message_id": id.encryptionID
        ])
        // Coalesce a burst and check for an edit or deletion before sending the selected answer.
        guard try await composing(client, last: last) else {
            try FileManager.default.removeItem(at: file)
            return
        }
        let message = Message(operation: response.operation, body: response.answer, thread: last.id, reply: id)
        try await client.mutation("threads:send_thread_message", args: message)
        response.delivered = true
        try JSONEncoder().encode(response).write(to: file, options: .atomic)
    }

    private func composing(_ client: PaeoniaConvexClient, last: Thread) async throws -> Bool {
        nonisolated struct Typing: Encodable {
            let couple: UUID
            let subject = "couple"
            let typing: Bool
            enum CodingKeys: String, CodingKey {
                case couple = "p_couple_id", subject = "p_subject_kind", typing = "p_is_typing"
            }
        }
        guard let couple = try client.encryption.requireOnlineIdentity().coupleID else { throw Refusal.pair }
        let path = "chatPresence:set_chat_typing"
        try await client.mutation(path, args: Typing(couple: couple, typing: true))
        try await Task.sleep(for: .milliseconds(900))
        let current = try await Self.latest(client)
        try await client.mutation(path, args: Typing(couple: couple, typing: false))
        return current?.id == last.id && current?.message == last.message && current?.text == last.text
    }

    private func decision(_ id: UUID, text: String, game: ConnectFourBoard?) throws -> Response {
        var previous: ReviewIntent?
        if FileManager.default.fileExists(atPath: file.path) {
            let prior = try JSONDecoder().decode(Response.self, from: Data(contentsOf: file))
            if prior.incoming == id { return prior }
            previous = prior.topic
        }
        let topic = model.topic(text, after: previous)
        let response = Response(
            incoming: id, operation: .init(clientID: UUID(), clientSequence: 1), topic: topic,
            answer: try Self.reply(to: topic, game: game)
        )
        try JSONEncoder().encode(response).write(to: file, options: .atomic)
        return response
    }

    private static func reply(to topic: ReviewIntent, game: ConnectFourBoard?) throws -> String {
        switch topic {
        case .game, .rules, .hint:
            return try gameReply(topic, game: game)
        case .photo:
            return "I saved a beach photo in Memories. Look for “A walk through the dunes”."
        case .drawing:
            return "I drew a little plane. Open the drawing in Us or add the drawing widget to your Home Screen."
        case .purchase:
            return "We already have access. To try subscribing, sign in with the purchase account in the review notes."
        case .presence:
            return "I’m here. In You, turn “Show when I’m here” off and back on to see how the avatar changes."
        default:
            return conversation(topic)
        }
    }

    private static func conversation(_ topic: ReviewIntent) -> String {
        switch topic {
        case .introduction:
            return "I’m Alex, Paeonia’s automated test partner. I reply here and play Four in a Row with you."
        case .privacy:
            return "Check our connection in You > Encryption & devices. Please keep personal details out of chat."
        case .call:
            return "I can’t answer calls. The review video shows a call between two phones and screen sharing."
        case .greeting:
            return "Hi! I got your message. Want to try a game?"
        case .goodbye:
            return "Thanks for trying Paeonia with me!"
        default:
            return "I can help you find the drawing or the beach photo, or play Four in a Row. Want to play?"
        }
    }

    private static func gameReply(_ topic: ReviewIntent, game: ConnectFourBoard?) throws -> String {
        if topic == .rules {
            return "Take turns dropping discs. Connect four across, down or diagonally to win. Want a hint?"
        }
        guard let game else { return "Open Games > Four in a Row and start a rematch. I’ll join you." }
        if topic == .hint {
            let column = try ReviewPlay.move(on: game)
            let win = game.applying(column)?.outcome?.winner == game.next
            let reason = win ? "That makes four!" : "Count from the left."
            return "Try column \(column + 1) in Four in a Row. \(reason)"
        }
        return "Your turn! Open Games > Four in a Row and tap a column. Want a hint?"
    }
}
