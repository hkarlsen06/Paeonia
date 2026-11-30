import Foundation

/// The one-line preview on a Chats row: who said it and what.
nonisolated struct DailyRowPreview: Equatable, Sendable {
    let sender: String
    let body: String
    /// The partner's answer the user hasn't opened yet. The row draws it scrambled.
    let isSealed: Bool

    var text: String {
        String(localized: .chatsCoupleChatPreview(sender, body))
    }
}
