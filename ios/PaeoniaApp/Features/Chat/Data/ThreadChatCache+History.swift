import Foundation

nonisolated extension ThreadChatSubjectDocument {
    mutating func withholdHistory() {
        messages = messages.map(\.withoutHistoryContent)
        if var timeline = gameTimeline {
            timeline.messages = timeline.messages.map(\.withoutHistoryContent)
            gameTimeline = timeline
        }
        rounds = nil
        gameResult = nil
    }
}

nonisolated extension ThreadChatCoreDocument {
    mutating func withholdHistory(keeping pending: Set<UUID>) {
        summariesBehindUnsent = nil
        for index in summaries.indices {
            guard let id = summaries[index].lastMessageID, !pending.contains(id) else { continue }
            summaries[index].lastMessageUnreadable = true
            summaries[index].lastMessageBody = nil
            summaries[index].lastMessageMediaType = nil
            summaries[index].lastMessageCall = nil
            summaries[index].lastMessageTalk = nil
            summaries[index].lastMessageLocationAsk = nil
        }
    }
}

nonisolated extension ThreadChatMessage {
    /// Keep the cursor and pending-operation identity. A missing key cannot
    /// turn a sent row into a deletion or let the previous body win a merge.
    var withoutHistoryContent: Self {
        guard !isUnsent, !isDeleted, unreadable != true else { return self }
        return Self(
            id: id, threadID: threadID, subjectID: subjectID, senderUserID: senderUserID,
            body: "", createdAt: createdAt, clientOperationID: clientOperationID, delivery: delivery,
            editedAt: editedAt, bodyRevision: bodyRevision, unreadable: true
        )
    }
}

extension FileThreadChatCache {
    /// The summary feed and message pages arrive independently. Scrub both
    /// saved copies of this message before publishing a change to readers.
    func applyUnavailablePreviews(
        _ previews: [ThreadChatSummary], replacing previous: [ThreadChatSummary], owner: UUID
    ) {
        guard previews.contains(where: { $0.lastMessageUnreadable == true }) else { return }
        let hidden = Set(previous.lazy.filter { $0.lastMessageUnreadable == true }.compactMap(\.lastMessageID))
        var refresh = false
        for summary in previews where summary.lastMessageUnreadable == true {
            guard let id = summary.lastMessageID else { continue }
            let subject = summary.subject.id
            let changed = updateSubject(owner, subject.uuidString) { document in
                func hide(_ message: ThreadChatMessage) -> ThreadChatMessage {
                    guard message.id == id, message.threadID == summary.threadID else { return message }
                    return message.withoutHistoryContent
                }
                document.messages = document.messages.map(hide)
                if var timeline = document.gameTimeline {
                    timeline.messages = timeline.messages.map(hide)
                    document.gameTimeline = timeline
                }
            }
            guard changed || !hidden.contains(id) else { continue }
            fetchOrder.overrideFetches(of: .messages(ownerUserID: owner, subjectID: subject))
            refresh = true
        }
        if refresh { LocalStoreChanges.post(.threadChat, ownerUserID: owner) }
    }

    func applyHistoryChange(
        from previous: [ThreadChatMessage], to messages: [ThreadChatMessage], owner: UUID, subject: UUID
    ) {
        let prior = Set(previous.lazy.filter { $0.unreadable == true }.map(\.id))
        let current = Set(messages.lazy.filter { $0.unreadable == true }.map(\.id))
        guard prior != current else { return }
        updateCore(owner) { core in
            guard let index = core.summaries.firstIndex(where: { $0.subject.id == subject }),
                  let id = core.summaries[index].lastMessageID, prior.contains(id) || current.contains(id),
                  let row = messages.first(where: { $0.id == id }), row.threadID == core.summaries[index].threadID,
                  !row.isUnsent, !row.isDeleted else { return }
            core.summaries[index].lastMessageUnreadable = row.unreadable
            core.summaries[index].lastMessageBody = row.unreadable == true ? nil : row.body
            core.summaries[index].lastMessageMediaType = row.summaryMediaType
        }
        LocalStoreChanges.post(.threadChat, ownerUserID: owner)
    }
}
