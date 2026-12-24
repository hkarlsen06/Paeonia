import Foundation

// What this phone has queued for Story Chain and the server has not confirmed.
// The ids are chosen on this phone, so a line can name its story and a retry
// after a lost response sends the same ids again.

/// A story this person started. The story id is chosen on this phone.
package nonisolated struct StoryChainQueuedStart: Codable, Equatable, Sendable {
    package let storyID: UUID
    package let gameID: UUID
    /// Nil when the starter writes their own first line.
    package var openingID: String?
    package var openingText: String?
    package let createdAt: Date
    package var choiceLanguage: String?

    package init(
        storyID: UUID,
        gameID: UUID,
        openingID: String? = nil,
        openingText: String? = nil,
        createdAt: Date,
        choiceLanguage: String? = nil
    ) {
        self.storyID = storyID
        self.gameID = gameID
        self.openingID = openingID
        self.openingText = openingText
        self.createdAt = createdAt
        self.choiceLanguage = choiceLanguage
    }
}

/// A line this person wrote. The line id is chosen on this phone.
package nonisolated struct StoryChainQueuedLine: Codable, Equatable, Sendable {
    package let storyID: UUID
    package let lineID: UUID
    /// The normalized text, as it goes to the server.
    package let text: String
    package let isLast: Bool
    /// The word this line gives to the next line.
    package var dareWord: String?
    /// The suggested word's id. Nil for a word the person typed.
    package var dareWordID: String?
    package let createdAt: Date
    package var choiceLanguage: String?
    package var previousLineID: UUID?

    package init(
        storyID: UUID,
        lineID: UUID,
        text: String,
        isLast: Bool,
        dareWord: String? = nil,
        dareWordID: String? = nil,
        createdAt: Date,
        choiceLanguage: String? = nil,
        previousLineID: UUID? = nil
    ) {
        self.storyID = storyID
        self.lineID = lineID
        self.text = text
        self.isLast = isLast
        self.dareWord = dareWord
        self.dareWordID = dareWordID
        self.createdAt = createdAt
        self.choiceLanguage = choiceLanguage
        self.previousLineID = previousLineID
    }
}

/// A title this person gave to a story.
package nonisolated struct StoryChainQueuedName: Codable, Equatable, Sendable {
    package let storyID: UUID
    package let title: String

    package init(storyID: UUID, title: String) {
        self.storyID = storyID
        self.title = title
    }
}

/// The queued Story Chain writes of one person, as the screens need them. A
/// write the server refused for good is no longer in flight, so it drops out of
/// this value and the screen falls back to the server's state.
package nonisolated struct StoryChainPendingWork: Equatable, Sendable {
    /// Oldest first.
    package var starts: [StoryChainQueuedStart] = []
    /// Oldest first.
    package var lines: [StoryChainQueuedLine] = []
    package var names: [StoryChainQueuedName] = []
    /// Finished stories this person moved past, with the mark still on this phone.
    package var seenStoryIDs: Set<UUID> = []
    /// A waiting move has had a try that did not get through, for any reason.
    package var hasFailedMoveAttempt = false
    /// A waiting move was tried again and the attempt failed for a reason other
    /// than having no connection, such as the server refusing it. The waiting
    /// screen then offers a retry.
    package var lastSendFailedWhileOnline = false

    package init(
        starts: [StoryChainQueuedStart] = [],
        lines: [StoryChainQueuedLine] = [],
        names: [StoryChainQueuedName] = [],
        seenStoryIDs: Set<UUID> = [],
        hasFailedMoveAttempt: Bool = false,
        lastSendFailedWhileOnline: Bool = false
    ) {
        self.starts = starts
        self.lines = lines
        self.names = names
        self.seenStoryIDs = seenStoryIDs
        self.hasFailedMoveAttempt = hasFailedMoveAttempt
        self.lastSendFailedWhileOnline = lastSendFailedWhileOnline
    }

    package static let none = StoryChainPendingWork()

    package var isEmpty: Bool {
        !hasMoveWaiting && seenStoryIDs.isEmpty
    }

    /// A move of the story (not a seen mark) waits to be sent.
    package var hasMoveWaiting: Bool {
        !starts.isEmpty || !lines.isEmpty || !names.isEmpty
    }
}
