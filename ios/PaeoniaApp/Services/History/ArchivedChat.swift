import Foundation

/// A chat's messages as the server last sent them. Search keeps them, so it asks only for the
/// messages that are new or changed since. It holds what a search can find and nothing more: a
/// message taken back or sent to view once, and a call, leaves only its name.
nonisolated struct ArchivedChat: Codable, Equatable, Sendable {
    let threadID: UUID
    private var rows: [UUID: ThreadChatNamedMessage] = [:]
    /// The chat's `updatedAt` when all of it was last compared with the server. Every change in a
    /// chat moves that date, so while it stays the same there is nothing to ask for.
    private var comparedAt: Date?
    /// Where the last comparison stopped, when it did not reach the start of the chat. The messages
    /// before this may be out of date or missing.
    private(set) var stoppedAt: ThreadChatMessageCursor?

    init(threadID: UUID) {
        self.threadID = threadID
    }

    var messages: [ThreadChatMessage] {
        rows.values.compactMap(\.message)
    }

    var takenBackIDs: [UUID] {
        rows.values.compactMap { $0.wasTakenBack == true ? $0.name.id : nil }
    }

    /// Some messages came without the key that opens them. They are asked for again each time.
    var hasUnreadable: Bool {
        rows.values.contains(where: \.isUnreadable)
    }

    func isCurrent(at updatedAt: Date) -> Bool {
        comparedAt == updatedAt && !hasUnreadable
    }

    func hasMessages(before cursor: ThreadChatMessageCursor?) -> Bool {
        guard let cursor else { return !rows.isEmpty }
        return rows.values.contains { $0.cursor < cursor }
    }

    /// The messages of the page this copy does not have as the server has them now.
    func missing(from page: ThreadChatNamedPage) -> [UUID] {
        let sent = Set(page.messages.map(\.name.id))
        return page.names.filter { rows[$0.id]?.name != $0 && !sent.contains($0.id) }.map(\.id)
    }

    /// Puts the page before `cursor` in place, with the `missing` messages of it. A message of that
    /// stretch the server no longer names is gone. Returns the page's oldest message.
    mutating func replace(
        before cursor: ThreadChatMessageCursor?, with page: ThreadChatNamedPage, missing: [ThreadChatNamedMessage]
    ) -> ThreadChatMessageCursor? {
        for message in page.messages + missing { rows[message.name.id] = message.archived }
        let named = Set(page.names.map(\.id))
        let oldest = page.names.compactMap { rows[$0.id]?.cursor }.min()
        rows = rows.filter { id, row in
            if named.contains(id) { return true }
            if let cursor, row.cursor >= cursor { return true }
            guard page.hasMore, let oldest else { return false }
            return row.cursor < oldest
        }
        return oldest
    }

    /// The comparison reached the start of the chat. `updatedAt` is nil when it was made in parts, on
    /// different days, so the next one starts over.
    mutating func finishComparing(at updatedAt: Date?) {
        comparedAt = updatedAt
        stoppedAt = nil
    }

    mutating func stopComparing(at cursor: ThreadChatMessageCursor?) {
        comparedAt = nil
        if let cursor { stoppedAt = cursor }
    }
}

private nonisolated extension ThreadChatNamedMessage {
    /// No message has this digest on the server, so an unreadable one never counts as up to date.
    static let unreadable = ""

    var isUnreadable: Bool { name.digest == Self.unreadable }

    var archived: Self {
        guard let message else { return self }
        if message.unreadable == true {
            return Self(name: .init(id: name.id, digest: Self.unreadable), createdAt: createdAt, message: nil)
        }
        if message.isDeleted { return Self(name: name, createdAt: createdAt, message: nil, wasTakenBack: true) }
        let isKept = !message.isServerRow && message.viewOnce == nil
        return isKept ? self : Self(name: name, createdAt: createdAt, message: nil)
    }
}
