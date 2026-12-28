@preconcurrency import ConvexMobile
import Foundation

/// Keeps the summaries of every chat current while the app is open: a question's chat, a
/// memory's comments and a story's replies. The summaries drive the last-message previews,
/// the unread marks, and the thread lookup for a chat that the partner just started.
/// `threads:get_conversation_threads` sends the chats that changed after a cursor, a page at a
/// time. The feed walks the pages from a little before the cursor kept in the chat cache
/// (`LiveFeedOverlap`) and merges each result into it. Messages of an open chat arrive through
/// `ThreadChatServicing.liveMessageUpdates`.
nonisolated struct ThreadChatLiveFeed: LiveFeed {
    private let cache: any ThreadChatCaching
    private let pendingOperationStore: any PendingSyncOperationPersisting

    init(cache: any ThreadChatCaching, pendingOperationStore: any PendingSyncOperationPersisting) {
        self.cache = cache
        self.pendingOperationStore = pendingOperationStore
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        guard let coupleID = session.activeCoupleID else {
            return
        }

        let kept = await cache.summaryCursor(ownerUserID: session.userID)
        await Self.pager.follow(
            from: kept?.coupleID == coupleID ? kept : nil,
            encryption: live.encryption,
            subscribe: { cursor in
                live.subscribe(
                    "threads:get_conversation_threads",
                    args: Self.arguments(for: cursor),
                    as: [ConversationThreadRow].self
                )
            },
            apply: { rows in
                guard !rows.isEmpty else { return .saved(last: nil) }
                let generation = await cache.purgeGeneration()
                let deletions = await pendingOperationStore.chatDeletions(ownerUserID: session.userID)
                let page = ThreadSummaryPage(rows: rows).hiding(deletions)
                // An unchanged result writes nothing, and the screens have nothing new to read.
                let changed = await cache.saveSummaryPage(
                    page, ownerUserID: session.userID, unlessPurgedSince: generation
                )
                guard !Task.isCancelled else { return .stop }
                if changed { LocalStoreChanges.post(.threadChat, ownerUserID: session.userID) }
                return .saved(last: page.cursor)
            }
        )
    }

    private static let pager = LiveFeedOverlap.Pager<ThreadSummaryCursor>(
        position: { $0.position },
        rereadingWindow: { $0.rereadingWindow }
    )

    private static func arguments(for cursor: ThreadSummaryCursor?) -> [String: ConvexEncodable?] {
        guard let cursor else {
            return [:]
        }
        return [
            "p_updated_after": LiveFeedOverlap.timestamp(cursor.updatedAt),
            "p_cursor_thread_id": cursor.threadID.uuidString.lowercased()
        ]
    }
}
