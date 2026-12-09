import Foundation

/// Where a photo or video sent to view once stands (`docs/features/view-once.md`). A kept one
/// is a normal message and has no state.
nonisolated enum ThreadChatViewOnce: String, Codable, Hashable, Sendable {
    /// The partner has not opened it. The sender can still keep it.
    case unopened
    /// The partner opened it. Its media is gone, or goes once the server's save window ends.
    case opened
    /// Nobody opened it in 30 days, and its media is gone.
    case expired
}

/// What a person does with a view-once message: the partner opens it, either of them keeps it
/// in the chat, or the partner takes a screenshot while it is open. These are the server's
/// `p_action` values.
nonisolated enum ThreadChatViewOnceAction: String, Codable, Hashable, Sendable {
    case open
    case save
    case screenshot
}

/// A queued action on a view-once message.
nonisolated struct ActOnViewOnceMessagePayload: Codable, Equatable, Sendable {
    let subjectID: UUID
    let messageID: UUID
    let action: ThreadChatViewOnceAction
}

/// The actions this phone queued that the server has not confirmed, in the order they were made.
nonisolated struct ThreadChatPendingViewOnceAction: Equatable, Sendable {
    let messageID: UUID
    let action: ThreadChatViewOnceAction
    let userID: UUID
    let at: Date
}

nonisolated extension ThreadChatMessage {
    var isViewOnce: Bool { viewOnce != nil }

    /// The message once `userID` did `action`, as far as this phone can show it before the
    /// server confirms, so the chat shows it at once and offline. A keep only adds "Saved by
    /// you": the card stays until the server returns the message with its media, because
    /// neither phone may have the file by then.
    func applying(_ action: ThreadChatViewOnceAction, by userID: UUID, at date: Date) -> ThreadChatMessage {
        var changed = self
        switch action {
        case .open:
            if viewOnce == .unopened { changed.viewOnce = .opened }
        case .save:
            if viewOnce == .unopened || viewOnce == .opened { changed.savedByUserID = userID }
        case .screenshot:
            if screenshotAt == nil, viewOnce != .expired { changed.screenshotAt = date }
        }
        return changed
    }

    /// A server result with this phone's unconfirmed view-once actions applied, so a result
    /// from before the server heard of them cannot bring a message back unopened.
    static func applyingViewOnceActions(
        _ incoming: [ThreadChatMessage],
        actions: [ThreadChatPendingViewOnceAction]
    ) -> [ThreadChatMessage] {
        guard !actions.isEmpty else { return incoming }
        let actionsByMessage = Dictionary(grouping: actions, by: \.messageID)
        return incoming.map { message in
            guard let pending = actionsByMessage[message.id], !message.isDeleted else { return message }
            return pending.reduce(message) { $0.applying($1.action, by: $1.userID, at: $1.at) }
        }
    }

    /// The media files of the messages that `shown` has as opened or expired while `cached`
    /// still has their files. Nobody can see those again, so they leave this phone. A message
    /// this phone is keeping holds on to them.
    static func mediaAssetIDsSeenOnce(
        in shown: [ThreadChatMessage],
        comparedTo cached: [ThreadChatMessage]
    ) -> [UUID] {
        let goneIDs = Set(
            shown.filter { ($0.viewOnce == .opened || $0.viewOnce == .expired) && $0.savedByUserID == nil }.map(\.id)
        )
        guard !goneIDs.isEmpty else { return [] }
        return cached.filter { goneIDs.contains($0.id) }.flatMap(\.mediaAssetIDs)
    }
}

extension Notification.Name {
    /// The server refused to keep a view-once message because it is gone. The object is the
    /// message's id. The open chat shows a banner.
    static let threadChatViewOnceGone = Notification.Name("ThreadChatViewOnceGone")
}
