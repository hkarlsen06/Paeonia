import Foundation

nonisolated extension ThreadMessageRow {
    /// ContentWire has already checked the signature and removed any remote
    /// verification fields. Compare its destination with the open chat.
    func belongs(to expected: UUID?, subjectID: UUID, game: GameKind? = nil) -> Bool {
        guard threadID == expected else { return false }
        guard let verifiedRoute else { return true }
        let parts = verifiedRoute.split(separator: ":")
        guard parts.count == 2 else { return false }
        let target = String(parts[1])
        switch parts[0] {
        case "thread": return target == threadID.encryptionID
        case "couple", "call": return game == nil && subjectID == ThreadChatSubject.coupleChatID
        case "daily", "memory", "story": return game == nil && target == subjectID.encryptionID
        case "game": return target == game?.rawValue
        default: return false
        }
    }
}
