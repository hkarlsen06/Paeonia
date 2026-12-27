import Foundation

extension ThreadChatViewModel {
    /// Loads the page of messages before the oldest one on this phone. A failed load
    /// leaves the list as it is, and scrolling to the top again tries once more.
    func loadOlderMessages() async {
        guard hasOlderMessages, !isLoadingOlderMessages,
              let ownerUserID = participants.currentUserID else { return }
        isLoadingOlderMessages = true
        defer { isLoadingOlderMessages = false }
        if case let .game(game) = subject {
            try? await service.loadOlderGameTimeline(ownerUserID: ownerUserID, subject: game)
            await readStore(ownerUserID: ownerUserID)
            return
        }
        guard let threadID else { return }
        guard let hasMore = try? await service.loadOlderMessages(
            ownerUserID: ownerUserID,
            subjectID: subject.id,
            threadID: threadID
        ) else { return }
        if !hasMore { hasReachedChatStart = true }
        await readStore(ownerUserID: ownerUserID)
    }

    /// Brings a message or answer that Search found onto the page, however old it is. The page's
    /// own refresh goes first, because it can drop older messages it has no connection to.
    /// Returns whether the page has it now.
    func bringBack(_ target: ThreadChatItemID) async -> Bool {
        if hasOnPage(target) { return true }
        for await isLoading in Observations({ self.isLoading }) where !isLoading { break }
        guard !hasOnPage(target), case let .message(messageID) = target else { return hasOnPage(target) }
        if case .game = subject {
            while !hasOnPage(target), hasOlderMessages, !Task.isCancelled {
                // A whole page can consist of game results between two messages.
                let previous = messages.count + gameReferences.count
                await loadOlderMessages()
                if messages.count + gameReferences.count == previous { break }
            }
        } else {
            await loadOlderMessages(through: messageID)
        }
        return hasOnPage(target)
    }

    private func loadOlderMessages(through messageID: UUID) async {
        guard let ownerUserID = participants.currentUserID, let threadID, !isLoadingOlderMessages else { return }
        isLoadingOlderMessages = true
        defer { isLoadingOlderMessages = false }
        guard let hasMore = try? await service.loadOlderMessages(
            ownerUserID: ownerUserID, subjectID: subject.id, threadID: threadID, through: messageID
        ) else { return }
        if !hasMore { hasReachedChatStart = true }
        await readStore(ownerUserID: ownerUserID)
    }

    private func hasOnPage(_ target: ThreadChatItemID) -> Bool {
        switch target {
        case let .message(id): message(withID: id) != nil
        case let .answer(id): chatRounds().contains { $0.answers.contains { $0.answerID == id } }
        case let .gameResult(source): gameReferences.contains { $0.source == source }
        }
    }
}
