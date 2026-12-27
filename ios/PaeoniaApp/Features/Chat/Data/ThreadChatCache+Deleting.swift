import Foundation

extension FileThreadChatCache {
    func forgetSeenPartnerAnswers(ownerUserID: UUID) {
        updateCore(ownerUserID) { $0.seenPartnerAnswerInstanceIDs = [] }
    }

    @discardableResult
    func markDeleted(ownerUserID: UUID, subjectID: UUID, messageID: UUID, at date: Date) -> [UUID] {
        var mediaAssetIDs: [UUID] = []
        updateSubject(ownerUserID, subjectID.uuidString) { document in
            guard let index = document.messages.firstIndex(where: { $0.id == messageID && !$0.isDeleted })
            else { return }
            let message = document.messages[index]
            mediaAssetIDs = message.mediaAssetIDs
            var gone = message.takenBack
            gone.deletedAt = date
            document.messages[index] = gone
            // Search reads the timeline, and the next older page copies its messages back into chat.
            if let row = document.gameTimeline?.messages.firstIndex(where: { $0.id == messageID }) {
                document.gameTimeline?.messages[row] = gone
            }
        }
        updateCore(ownerUserID) { $0.clearLastMessage(ifID: messageID) }
        return mediaAssetIDs
    }

    @discardableResult
    func markDeletedInAnyChat(ownerUserID: UUID, messageID: UUID, at date: Date) -> [UUID] {
        let key = subjectKeys(ownerUserID).first { key in
            subjectDocument(ownerUserID, key).messages.contains { $0.id == messageID }
        }
        guard let key, let subjectID = UUID(uuidString: key) else {
            updateCore(ownerUserID) { $0.clearLastMessage(ifID: messageID) }
            return []
        }
        return markDeleted(ownerUserID: ownerUserID, subjectID: subjectID, messageID: messageID, at: date)
    }
}
