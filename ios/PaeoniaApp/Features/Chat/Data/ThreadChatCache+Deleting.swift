import Foundation

extension ThreadChatCaching {
    func takeBackUnsent(ownerUserID: UUID, subjectID: UUID, clientOperationID: UUID) {
        discardUnsent(ownerUserID: ownerUserID, subjectID: subjectID, clientOperationID: clientOperationID)
    }
}

extension FileThreadChatCache {
    func forgetSeenPartnerAnswers(ownerUserID: UUID) {
        updateCore(ownerUserID) { $0.seenPartnerAnswerInstanceIDs = [] }
    }

    func discardFailed(ownerUserID: UUID, clientOperationID: UUID) {
        discards &+= 1
        for key in subjectKeys(ownerUserID) {
            updateSubject(ownerUserID, key) { document in
                document.messages.removeAll { $0.clientOperationID == clientOperationID && $0.delivery == .failed }
            }
        }
    }

    func discardUnsent(ownerUserID: UUID, subjectID: UUID, clientOperationID: UUID) {
        discards &+= 1
        updateSubject(ownerUserID, subjectID.uuidString) { document in
            document.messages.removeAll { $0.clientOperationID == clientOperationID && $0.isUnsent }
        }
    }

    func takeBackUnsent(ownerUserID: UUID, subjectID: UUID, clientOperationID: UUID) {
        let gone = messages(ownerUserID: ownerUserID, subjectID: subjectID).first {
            $0.clientOperationID == clientOperationID && $0.isUnsent
        }
        discardUnsent(ownerUserID: ownerUserID, subjectID: subjectID, clientOperationID: clientOperationID)
        guard let gone else { return }
        let left = messages(ownerUserID: ownerUserID, subjectID: subjectID)
        updateCore(ownerUserID) { $0.takeBackLastMessage(gone.id, leaving: left) }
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
