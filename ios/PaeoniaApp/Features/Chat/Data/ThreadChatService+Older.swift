import Foundation

extension ThreadChatService {
    func loadOlderMessages(
        ownerUserID: UUID, subjectID: UUID, threadID: UUID, through messageID: UUID
    ) async throws -> Bool {
        let generation = await cache.purgeGeneration()
        let cached = await cache.messages(ownerUserID: ownerUserID, subjectID: subjectID)
        var before = Self.oldestConfirmedCursor(in: cached)
        var older: [ThreadChatMessage] = []
        var hasMore = before != nil
        for _ in 0 ..< Self.pagesBackToAMessage {
            guard hasMore, let oldest = before, !older.contains(where: { $0.id == messageID }) else { break }
            try Task.checkCancellation()
            let page = try await gateway.loadMessages(
                threadID: threadID, subjectID: subjectID, before: oldest, limit: Self.largestPage
            )
            older = page.messages + older
            before = Self.oldestConfirmedCursor(in: page.messages)
            hasMore = page.hasMore && before != nil
        }
        // One write for all pages. A failed page keeps none of them, so the phone never has a gap.
        await cache.mergeOlderMessages(
            await withDeletions(older, cached: cached, ownerUserID: ownerUserID),
            ownerUserID: ownerUserID,
            subjectID: subjectID,
            unlessPurgedSince: generation
        )
        return hasMore
    }

    /// The most messages the server sends at once.
    private static let largestPage = 100
    /// Search reads 50 pages back, and the person can have written more since.
    private static let pagesBackToAMessage = 60
}
