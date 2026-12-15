@preconcurrency import ConvexMobile
import Foundation

/// Keeps the couple's memories in the local store up to date.
///
/// `memories:get_memories` returns every row changed after a cursor, oldest first, a page at a
/// time. A memory the partner hides or deletes comes back as a changed row, so it disappears here
/// too. The feed walks the pages from a little before the stored cursor (`LiveFeedOverlap`), saves
/// each result, stores the cursor as it moves forward, and listens once a page comes back empty.
/// A first launch with a long history pages through it the same way.
nonisolated struct MemoryLiveFeed: LiveFeed {
    /// The Memories tab reads the store, the Questions tab lists the memory chats, and the Us
    /// tab's card after a visit asks for photos until the person's are in the visit's memory.
    /// The feed starts at the stored cursor, so a visit catches up.
    var activation: LiveFeedActivation {
        .whileNeeded([.memoriesTab, .questionsTab, .usTab])
    }

    private let memoryStore: any MemoryRecordPersisting
    private let stateStore: any SyncStatePersisting
    private let retryDelay: Duration
    private let readAgainAfter: Duration

    init(
        memoryStore: any MemoryRecordPersisting,
        stateStore: any SyncStatePersisting,
        retryDelay: Duration = .seconds(5),
        readAgainAfter: Duration = .seconds(LiveFeedOverlap.window)
    ) {
        self.memoryStore = memoryStore
        self.stateStore = stateStore
        self.retryDelay = retryDelay
        self.readAgainAfter = readAgainAfter
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        guard let coupleID = session.activeCoupleID else {
            return
        }

        let scope = SyncStreamScope(kind: .couple, id: coupleID)
        let stored = try? await stateStore.cursor(ownerUserID: session.userID, scope: scope, streamKey: .memories)
        await Self.pager.follow(
            from: stored.flatMap { $0.updatedAt == nil ? nil : $0 },
            readAgainAfter: readAgainAfter,
            encryption: live.encryption,
            subscribe: { cursor in
                live.subscribe("memories:get_memories", args: Self.arguments(for: cursor), as: [MemoryRemoteRow].self)
            },
            apply: { rows in
                guard let last = rows.last else { return .saved(last: nil) }
                do {
                    try await memoryStore.saveRemote(
                        rows, ownerUserID: session.userID, mergePolicy: .preserveLocalChanges
                    )
                } catch {
                    // Subscribe again from the old cursor once the store recovers.
                    try? await Task.sleep(for: retryDelay)
                    return .retry
                }
                return .saved(last: SyncCursor(updatedAt: last.syncUpdatedAt, tieID: last.memoryID))
            },
            keep: { cursor in
                do {
                    try await stateStore.markSucceeded(
                        ownerUserID: session.userID,
                        scope: scope,
                        streamKey: .memories,
                        cursor: cursor,
                        at: Date()
                    )
                    return true
                } catch {
                    try? await Task.sleep(for: retryDelay)
                    return false
                }
            }
        )
    }

    private static let pager = LiveFeedOverlap.Pager<SyncCursor>(
        position: { cursor in
            guard let updatedAt = cursor.updatedAt, let tieID = cursor.tieID else { return nil }
            return LiveFeedPosition(updatedAt: updatedAt, id: tieID)
        },
        rereadingWindow: { cursor in
            guard let updatedAt = cursor.updatedAt else { return cursor }
            return SyncCursor(
                updatedAt: updatedAt.addingTimeInterval(-LiveFeedOverlap.window),
                tieID: LiveFeedOverlap.lowestID
            )
        }
    )

    private static func arguments(for cursor: SyncCursor?) -> [String: ConvexEncodable?] {
        guard let cursor, let updatedAt = cursor.updatedAt else {
            return [:]
        }
        var args: [String: ConvexEncodable?] = ["p_updated_after": LiveFeedOverlap.timestamp(updatedAt)]
        if let tieID = cursor.tieID {
            args["p_cursor_memory_id"] = tieID.uuidString
        }
        return args
    }
}
