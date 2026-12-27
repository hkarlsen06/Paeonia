import Foundation

/// The one-line preview on a Chats row: who said it and what.
nonisolated struct DailyRowPreview: Equatable, Sendable {
    let isOwn: Bool
    /// "You" or the partner's name, for VoiceOver. The row shows the sender's avatar instead.
    let sender: String
    let body: String
    /// The partner's answer the user hasn't opened yet. The row draws it scrambled.
    let isSealed: Bool
    /// Where the chat's newest message stands, when that is what the row shows.
    var status: ThreadChatStatus?

    var spokenText: String {
        let line = String(localized: .chatsCoupleChatPreview(sender, body))
        guard let status = status?.spoken(partnerName: sender) else { return line }
        return "\(line). \(status)"
    }
}
