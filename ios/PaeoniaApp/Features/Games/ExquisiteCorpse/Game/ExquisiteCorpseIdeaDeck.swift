import Foundation

/// Reopening the game deals the same order for this part. Shuffle walks through
/// the deck and starts over at the end.
package nonisolated struct ExquisiteCorpseIdeaDeck: Equatable, Sendable {
    package let ideas: [RemoteExquisiteCorpseIdea]
    package private(set) var index: Int

    /// Starts at the idea with `ideaID`, so a draft restores the same chip. An
    /// id that is not in the deck, such as one from before the game language
    /// changed, starts at the first idea.
    package init(ideas: [RemoteExquisiteCorpseIdea], restoring ideaID: String? = nil) {
        self.ideas = ideas
        index = ideaID.flatMap { id in ideas.firstIndex { $0.id == id } } ?? 0
    }

    /// Nil when this part has no ideas.
    package var current: RemoteExquisiteCorpseIdea? {
        ideas.indices.contains(index) ? ideas[index] : nil
    }

    /// Moves to the next idea and returns it. After the last idea comes the first.
    @discardableResult
    package mutating func next() -> RemoteExquisiteCorpseIdea? {
        guard !ideas.isEmpty else {
            return nil
        }
        index = (index + 1) % ideas.count
        return current
    }
}
