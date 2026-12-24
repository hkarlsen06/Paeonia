import Foundation

/// The one-line preview on a Chats row: who said it and what.
nonisolated struct DailyRowPreview: Equatable, Sendable {
    let isOwn: Bool
    /// "You" or the partner's name, for VoiceOver. The row shows the sender's avatar instead.
    let sender: String
    let body: String
    /// The partner's answer the user hasn't opened yet. The row draws it scrambled.
    let isSealed: Bool

    var spokenText: String {
        String(localized: .chatsCoupleChatPreview(sender, body))
    }
}
