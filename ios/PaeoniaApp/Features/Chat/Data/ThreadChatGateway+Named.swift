import Foundation

/// A message in one state: its id, and the server's digest of everything it sends of the message. An
/// edit, a reaction or taking the message back changes the digest.
nonisolated struct ThreadChatMessageName: Codable, Hashable, Sendable {
    let id: UUID
    let digest: String
}

nonisolated extension ThreadChatMessageName {
    /// The server writes `<message id>:<digest>`.
    init?(_ text: String) {
        let parts = text.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let id = UUID(uuidString: String(parts[0])) else { return nil }
        self.init(id: id, digest: String(parts[1]))
    }
}

nonisolated struct ThreadChatNamedMessage: Codable, Equatable, Sendable {
    let name: ThreadChatMessageName
    let createdAt: Date
    /// Nil for a message no chat shows.
    let message: ThreadChatMessage?
    /// Only an explicit deletion is final. A missing key or a view-once photo can change later.
    var wasTakenBack: Bool?

    var cursor: ThreadChatMessageCursor {
        ThreadChatMessageCursor(createdAt: createdAt, messageID: name.id)
    }
}

/// A page of a chat, oldest first, for a reader that keeps its own copy and asks only for the
/// messages whose name it lacks.
nonisolated struct ThreadChatNamedPage: Sendable {
    var names: [ThreadChatMessageName]
    /// The messages themselves, when the request asked for them.
    var messages: [ThreadChatNamedMessage] = []
    var hasMore: Bool
}

extension LiveThreadChatGateway {
    /// The server's largest page of messages (`MAX_MESSAGE_PAGE`).
    private static let largestPage = 100

    func loadNamedPage(
        threadID: UUID, subject: ThreadChatSubject, before: ThreadChatMessageCursor?, isWhole: Bool
    ) async throws -> ThreadChatNamedPage {
        var request = ThreadMessagesRequest(threadID: threadID, limit: Self.largestPage, before: before)
        request.newest = isWhole ? Self.largestPage : 0
        let row: ThreadMessagesPageRow = try await client.query("threads:get_thread_messages", args: request)
        // A chat the reader may no longer open comes as an empty page without names.
        guard let window = row.window ?? (row.messages.isEmpty ? [] : nil) else {
            throw ThreadChatServiceError.missingResponse
        }
        return ThreadChatNamedPage(
            names: try window.map {
                guard let name = ThreadChatMessageName($0) else { throw ThreadChatServiceError.missingResponse }
                return name
            },
            messages: try named(row.messages, threadID: threadID, subject: subject),
            hasMore: row.hasMore
        )
    }

    func loadNamedMessages(
        _ ids: [UUID], threadID: UUID, subject: ThreadChatSubject
    ) async throws -> [ThreadChatNamedMessage] {
        var request = ThreadMessagesRequest(threadID: threadID, limit: Self.largestPage)
        request.messageIDs = ids
        let row: ThreadMessagesPageRow = try await client.query("threads:get_thread_messages", args: request)
        return try named(row.messages, threadID: threadID, subject: subject)
    }

    private func named(
        _ rows: [ThreadMessageRow], threadID: UUID, subject: ThreadChatSubject
    ) throws -> [ThreadChatNamedMessage] {
        let game: GameKind? = if case let .game(game) = subject { game.kind } else { nil }
        return try rows.map { row in
            guard row.belongs(to: threadID, subjectID: subject.id, game: game) else {
                throw ContentProtectionError.wrongContext
            }
            guard let digest = row.digest else { throw ThreadChatServiceError.missingResponse }
            return ThreadChatNamedMessage(
                name: ThreadChatMessageName(id: row.messageID, digest: digest), createdAt: row.createdAt,
                message: row.message(subjectID: subject.id)
            )
        }
    }
}
