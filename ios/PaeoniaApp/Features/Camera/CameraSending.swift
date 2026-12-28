import Foundation

/// The camera tab's way into the outbox, and what shows a sent picture on the other screens at once.
struct CameraSending {
    /// Returns what was saved, or nil when nothing was.
    typealias Send = (
        _ media: StoryPostMedia, _ choice: CameraSendChoice, _ words: String, _ accessibilityText: String
    ) async -> CameraSender.Saved?

    let sender: CameraSender
    let stories: StoriesViewModel
    let memories: MemoriesViewModel

    /// Nil for a chat or memory service with no outbox of its own, as in previews.
    init?(stories: StoriesViewModel, memories: MemoriesViewModel, chats: any ThreadChatServicing) {
        var records = (memories.memoryService as? MemoryDataService)?.memoryStore
        var chatCache = (chats as? ThreadChatService)?.cache
        #if DEBUG
        // Developer scenarios keep nothing, and send nowhere.
        if DeveloperScenarioLaunch.destination() != .production {
            records = records ?? (memories.memoryService as? DeveloperScenarioMemoryDataService)?.repository
                ?? InMemoryMemoryRecordRepository()
            chatCache = chatCache ?? InMemoryThreadChatCache()
        }
        #endif
        guard let records, let chatCache else { return nil }
        self.stories = stories
        self.memories = memories
        sender = CameraSender(
            outbox: stories.pendingOperationStore, memories: records, chats: chats, chatCache: chatCache,
            imageCache: memories.mediaImageCache, operationProvider: SyncClientOperationFactory.shared,
            currentAccount: { [weak stories] in stories?.account }
        )
    }

    /// Sends for the person signed in now, in the relationship they are in now, and nobody after them.
    func begin() -> Send? {
        guard let account = sender.currentAccount() else { return nil }
        let token = LocalPrivacyWriteGuard.shared.ownWorkToken(ownerUserID: account.userID)
        return { media, choice, words, accessibilityText in
            guard let saved = await sender.send(
                media, to: choice, words: words, accessibilityText: accessibilityText, from: account, token: token
            ) else { return nil }
            await show(saved, of: account)
            // Its own task, so leaving the camera doesn't cancel the send.
            Task {
                await stories.syncNow()
                if saved.memory != nil { await memories.load() }
            }
            return saved
        }
    }

    /// Hands the editor a picture whose Send the app never finished, because it closed.
    func restoreUnsent(_ receive: (StoryDraft) async -> Bool) async {
        guard let account = sender.currentAccount() else { return }
        let unsent = sender.unsentPicture(of: account)
        guard let picture = await unsent.read(), sender.currentAccount() == account, await receive(picture)
        else { return }
        await unsent.remove()
    }

    private func show(_ saved: CameraSender.Saved, of account: CameraSender.Account) async {
        if !saved.messages.isEmpty { LocalStoreChanges.post(.threadChat, ownerUserID: account.userID) }
        if let story = saved.story {
            await stories.didQueue(story, authorID: account.userID, videoGeneration: saved.videoGeneration)
        }
        if saved.memory != nil { await memories.load() }
    }
}
