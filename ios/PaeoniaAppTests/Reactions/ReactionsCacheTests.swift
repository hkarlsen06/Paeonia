import Foundation
import Testing
@testable import PaeoniaApp

/// The reactions cache keeps what `reactions:get_reactions` sent page by page: a change replaces
/// its person's reaction on its thing, a taken back one goes, and the cursor moves on.
struct ReactionsCacheTests {
    private let owner = UUID()
    private let partner = UUID()
    private let couple = UUID()
    private let story = ReactionTarget.story(UUID())
    private let memory = ReactionTarget.memory(UUID())

    private func makeCache() -> FileReactionsCache {
        FileReactionsCache(directoryURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("ReactionsCacheTests-\(UUID().uuidString)", isDirectory: true))
    }

    private func page(_ changes: [ReactionChange], cursor: String?, couple: UUID? = nil) -> RemoteReactions {
        RemoteReactions(coupleID: couple ?? self.couple, reactions: changes, nextCursor: cursor)
    }

    @Test func pagesMergeInOrderAndATakenBackReactionGoes() async {
        let cache = makeCache()
        await cache.apply(page([
            ReactionChange(target: story, userID: partner, emoji: "❤️"),
            ReactionChange(target: memory, userID: owner, emoji: "😂"),
        ], cursor: "a"), ownerUserID: owner)
        await cache.apply(page([
            ReactionChange(target: story, userID: partner, emoji: "👍🏽"),
            ReactionChange(target: memory, userID: owner, emoji: nil),
        ], cursor: "b"), ownerUserID: owner)

        #expect(await cache.rows(ownerUserID: owner) == [
            ReactionRow(target: story, reaction: EmojiReaction(userID: partner, emoji: "👍🏽"))
        ])
        #expect(await cache.cursor(ownerUserID: owner, coupleID: couple) == "b")
    }

    @Test func aPageOfAnotherCoupleStartsOver() async {
        let cache = makeCache()
        let first = page([ReactionChange(target: story, userID: partner, emoji: "❤️")], cursor: "a")
        await cache.apply(first, ownerUserID: owner)
        let next = UUID()
        let other = page([ReactionChange(target: memory, userID: partner, emoji: "😂")], cursor: "z", couple: next)
        await cache.apply(other, ownerUserID: owner)

        #expect(await cache.rows(ownerUserID: owner) == [
            ReactionRow(target: memory, reaction: EmojiReaction(userID: partner, emoji: "😂"))
        ])
        #expect(await cache.cursor(ownerUserID: owner, coupleID: couple) == nil)
        #expect(await cache.cursor(ownerUserID: owner, coupleID: next) == "z")
    }
}
