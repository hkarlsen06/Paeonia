import Foundation

/// What the phone already holds, as Search reads it. Search never sends what the person typed
/// anywhere, so it finds only what is in here. `SearchLocalContentLoader` fills it from the
/// phone's own copies, which leaving the relationship and signing out clear.
nonisolated struct SearchLocalContent: Sendable {
    var memories: [MemoryRecord] = []
    var stories: [Story] = []
    /// The couple's chats, each with the messages this phone keeps of it.
    var chats: [SearchChat] = []
    /// Questions with the rounds and answers this phone keeps of them.
    var questions: [SearchQuestion] = []
    /// A topic's name in the person's language, by topic key.
    var topicTitles: [String: String] = [:]
    var storyChain: [SearchStoryChainStory] = []
    /// The language of the questions' wording.
    var locale: Locale = .current
    /// Some of the couple's chats, answers or Story Chain stories may be missing from this phone,
    /// so a search can miss them. False only when the phone can tell it holds all of them.
    var historyIsPartial = false
}

/// One chat and the messages this phone keeps of it, oldest first.
nonisolated struct SearchChat: Sendable {
    let summary: ThreadChatSummary
    let messages: [ThreadChatMessage]
}

/// One question and the rounds this phone keeps of it. Each round's answers are the ones the
/// server let this person read, as one copy sent them, so a removed answer does not come back
/// from an older copy.
nonisolated struct SearchQuestion: Sendable {
    let questionID: UUID
    /// Oldest first.
    let rounds: [DailyQuestionRow]
    let answers: [DailyAnswerDetailRow]

    /// Some round has answers from both partners, which is what opens the question's page.
    var isShared: Bool {
        liveRounds.contains { $0.ownAnswerID != nil && $0.partnerAnswerID != nil }
    }

    /// The rounds that still count. A question swapped for another one is not the couple's.
    var liveRounds: [DailyQuestionRow] {
        rounds.filter { $0.instanceStatus == "active" }
    }

    var topicKey: String? {
        rounds.last { $0.topicKey != nil }?.topicKey
    }
}

/// A finished Story Chain story. A story from the first page of "Our stories" has only its
/// title and first line on this phone.
nonisolated struct SearchStoryChainStory: Sendable {
    let id: UUID
    let title: String?
    /// The opening, then the lines in order.
    let parts: [String]
    let finishedAt: Date
}
