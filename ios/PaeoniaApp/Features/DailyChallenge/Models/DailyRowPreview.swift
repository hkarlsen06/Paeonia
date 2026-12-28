import Foundation

/// The one-line preview on a Chats row: who said it and what.
nonisolated struct DailyRowPreview: Equatable, Sendable {
    let isOwn: Bool
    /// "You" or the partner's name, for VoiceOver. The row shows the sender's avatar instead.
    let sender: String
    let body: String
    /// The partner's answer the user hasn't opened yet. The row draws it scrambled.
    let isSealed: Bool
    /// Where the newest message or answer stands, whichever the row shows.
    var status: ThreadChatStatus?
    /// The row shows an answer, not a message from the chat.
    var isAnswer = false

    var spokenText: String {
        let line = String(localized: .chatsCoupleChatPreview(sender, body))
        guard let status = status?.spoken(partnerName: sender) else { return line }
        return "\(line). \(status)"
    }
}
