import Foundation

extension ImportProof {
    nonisolated private struct Access: Decodable {
        struct Relationship: Decodable {
            let partnerNickname: String?
            let name: String?
            enum CodingKeys: String, CodingKey {
                case partnerNickname = "partner_nickname"
                case name = "partner_account_name"
            }
        }
        let relationship: Relationship?
        enum CodingKeys: String, CodingKey { case relationship = "relationship_state" }
    }

    static func checkPersonalNames(_ owner: TestPhone, _ partner: TestPhone) async throws {
        let profile = "identity:ensure_current_user"
        let current: RemoteProfile = try await owner.client.mutation(profile)
        let fromLive = try owner.live(RemoteProfile.self, profile)
        try verify(current.displayName == "Åse Ek" && fromLive.displayName == current.displayName, "chosen name")
        let raw = try PaeoniaConvexClient.decoder.decode(RemoteProfile.self, from: owner.raw(profile))
        guard let wire = raw.displayName else { throw Failure("personal name") }
        let header = try owner.client.encryption.inspect(wire)
        try verify(header.imported && header.binding.audience == .personal, "personal provenance")
        do {
            _ = try partner.client.encryption.open(wire, for: header.binding)
            throw Failure("personal key shared with partner")
        } catch is ContentProtectionError {}
        let access = "access:get_access_snapshot"
        let rows: [Access] = try await owner.client.query(access)
        try verify(rows.first?.relationship?.partnerNickname == "Søtnos", "private nickname")
        let live = try owner.live([Access].self, access)
        try verify(live.first?.relationship?.partnerNickname == "Søtnos", "live nickname")
    }

    static func checkNames(_ owner: TestPhone, _ partner: TestPhone) async throws {
        try await checkPersonalNames(owner, partner)
        let access = "access:get_access_snapshot"
        let other: [Access] = try await partner.client.query(access)
        try verify(other.first?.relationship?.partnerNickname == nil, "nickname withheld")
        try verify(other.first?.relationship?.name == nil, "name requires an explicit share")
        let replaced = try await owner.client.seedProfileNameIfAbsent("Provider Override")
        try verify(!replaced, "chosen owner name retained")
        try await owner.client.shareProfileNameIfNeeded()
        let shared: [Access] = try await partner.client.query(access)
        try verify(shared.first?.relationship?.name == "Åse Ek", "verified profile share")
        try verify(shared.first?.relationship?.partnerNickname == nil, "nickname stays private after share")
        let liveShare = try partner.live([Access].self, access)
        try verify(liveShare.first?.relationship?.name == "Åse Ek", "live profile share")
    }

    nonisolated private struct Reaction: Decodable, Equatable { let emoji: String }

    nonisolated private struct Chat: Decodable, Equatable {
        struct Message: Decodable, Equatable {
            let body: String
            let reactions: [Reaction]
        }
        let messages: [Message]
    }

    nonisolated private struct ThreadQuery: Encodable {
        let threadID: UUID
        let limit = 30
        enum CodingKeys: String, CodingKey {
            case threadID = "p_thread_id"
            case limit = "p_limit"
        }
    }

    nonisolated private struct Memory: Decodable, Equatable {
        struct Place: Decodable, Equatable { let name: String }
        let title: String
        let place: Place
        let partnerNote: String
        enum CodingKeys: String, CodingKey {
            case title, place
            case partnerNote = "partner_note_body"
        }
    }

    nonisolated private struct Counts: Decodable, Equatable {
        struct Countdown: Decodable, Equatable { let title: String }
        let countdowns: [Countdown]
    }

    nonisolated private struct Preview: Decodable, Equatable {
        let text: String?
        enum CodingKeys: String, CodingKey { case text = "last_message_body" }
    }

    static func checkEmptyChat(_ phone: TestPhone, priorThread: UUID) async throws {
        let previews: [Preview] = try await phone.client.query("threads:get_conversation_threads")
        let page: Chat = try await phone.client.query(
            "threads:get_thread_messages", args: ThreadQuery(threadID: priorThread)
        )
        try verify(previews.isEmpty && page.messages.isEmpty, "old chat unavailable even by known ID")
    }

    static func checkChat(_ bob: TestPhone, _ setup: Setup) async throws {
        let messages = "threads:get_thread_messages"
        let page: Chat = try await bob.client.query(messages, args: ThreadQuery(threadID: setup.thread))
        let expected = (0..<14).map { "chat-\($0)-" + setup.marker }
        try verify(page.messages.count == 14 && Set(page.messages.map(\.body)) == Set(expected), "all message bodies")
        try verify(page.messages.flatMap(\.reactions).map(\.emoji) == ["💛"], "reaction")
        try verify(try bob.live(Chat.self, messages) == page, "live chat")
        let encrypted = try PaeoniaConvexClient.decoder.decode(Chat.self, from: bob.raw(messages))
        for message in encrypted.messages {
            let header = try bob.client.encryption.inspect(message.body)
            try verify(header.imported && header.binding.audience == .shared, "imported message provenance")
        }
        guard let wire = encrypted.messages.first?.body else { throw Failure("missing historical message") }
        try rejectRelabeling(wire, on: bob)
        let inbox = "threads:get_conversation_threads"
        let previews: [Preview] = try await bob.client.query(inbox)
        try verify(previews.first?.text == expected.last, "historical chat preview")
        try verify(try bob.live([Preview].self, inbox) == previews, "live preview")
    }

    static func checkShared(_ bob: TestPhone, _ setup: Setup) async throws {
        try await checkChat(bob, setup)
        let notes = "stories:get_stories"
        let stories: Stories = try await bob.client.query(notes)
        try verify(stories.notes.first { $0.userID == setup.owner }?.text == "note-" + setup.marker, "authorized note")
        try verify(stories.notes.first { $0.userID == setup.partner }?.text.isEmpty == true, "partner note withheld")
        try verify(try bob.live(Stories.self, notes).notes.map(\.text) == stories.notes.map(\.text), "live note")
        let memories = "memories:get_memories"
        let saved: [Memory] = try await bob.client.query(memories)
        try verify(saved.first?.title == "memory-" + setup.marker && saved.first?.place.name == "Førde", "memory")
        try verify(saved.first?.partnerNote == "diary-" + setup.marker, "memory note")
        try verify(try bob.live([Memory].self, memories) == saved, "live memory")
        let dates = "countdowns:get_countdowns"
        let counts: Counts = try await bob.client.query(dates)
        try verify(counts.countdowns.first?.title == "❤️" + setup.marker, "countdown title")
        try verify(try bob.live(Counts.self, dates) == counts, "live countdown")
    }

    /// The import label is part of the signed, authenticated header.
    private static func rejectRelabeling(_ wire: String, on phone: TestPhone) throws {
        let encryption = phone.client.encryption
        let header = try encryption.inspect(wire)
        var fields = wire.components(separatedBy: ".")
        fields[1] = header.binding.audience.rawValue
        do {
            _ = try encryption.open(fields.joined(separator: "."), for: header.binding, author: header.author)
            throw Failure("an imported message lost its label")
        } catch is ContentProtectionError {}
    }

    nonisolated private struct Daily: Decodable, Equatable {
        struct Detail: Decodable, Equatable {
            let answerID: UUID
            let textBody: String?
            let selectedUserID: UUID?
            let visible: Bool
            enum CodingKeys: String, CodingKey {
                case answerID = "answer_id"
                case textBody = "text_body"
                case selectedUserID = "selected_user_id"
                case visible = "can_view_answer"
            }
        }
        let answers: [Detail]
        enum CodingKeys: String, CodingKey { case answers = "answer_details" }
    }

    nonisolated private struct Reply: Encodable {
        let instanceID: UUID
        let payload: [String: String]
        let operationID = UUID()
        let clientID = UUID()
        let sequence = 1
        let createdAt = Date()
        enum CodingKeys: String, CodingKey {
            case instanceID = "p_instance_id"
            case payload = "p_payload"
            case operationID = "p_client_operation_id"
            case clientID = "p_client_id"
            case sequence = "p_client_sequence"
            case createdAt = "p_local_created_at"
        }
    }

    static func checkDaily(_ alice: TestPhone, _ bob: TestPhone, _ setup: Setup) async throws {
        let path = "dailyQuestionChat:get_daily_question_chat"
        let args = ["p_couple_id": setup.couple, "p_question_id": setup.question]
        func read(_ viewer: TestPhone, visible: Bool) async throws {
            let result: Daily = try await viewer.client.query(path, args: args)
            try verify(try viewer.live(Daily.self, path) == result, "live daily answer")
            guard let row = result.answers.first(where: { $0.answerID == setup.answer }) else {
                throw Failure("answer missing")
            }
            try verify(row.visible == visible, "daily release")
            try verify(row.textBody == (visible ? "daily-" + setup.marker : nil), "daily text")
            try verify(row.selectedUserID == (visible ? setup.partner : nil), "daily partner choice")
        }
        try await read(alice, visible: true)
        try await read(bob, visible: false)
        let payload = [
            "answer_id": UUID().encryptionID, "expected_owner_id": setup.partner.encryptionID,
            "expected_couple_id": setup.couple.encryptionID, "text": "new-answer-" + setup.marker
        ]
        let reply = Reply(instanceID: setup.instance, payload: payload)
        let _: UUID = try await bob.client.mutation("daily:submit_daily_answer", args: reply)
        try await read(bob, visible: true)
    }
}
