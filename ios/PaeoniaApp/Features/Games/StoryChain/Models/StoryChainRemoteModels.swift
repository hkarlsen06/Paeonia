import Foundation

/// Where the couple's Story Chain game is. `choosing_opening` is the time
/// between two stories, and also before the first one.
package nonisolated enum StoryChainGameState: String, Codable, Sendable {
    case choosingOpening = "choosing_opening"
    case writing
    case titling
}

package nonisolated enum StoryChainStoryState: String, Codable, Sendable {
    /// Lines are being added.
    case writing
    /// The last line is written and the partner is choosing a title.
    case titling
    case finished
}

/// One of the three opening lines Paeonia offers. Only the partner whose turn it
/// is to start a story receives these.
package nonisolated struct RemoteStoryOpening: Codable, Equatable, Identifiable, Sendable {
    package let openingID: String
    package let text: String
    package var language: String?

    package init(openingID: String, text: String, language: String? = nil) {
        self.openingID = openingID
        self.text = text
        self.language = language
    }

    package var id: String { openingID }

    enum CodingKeys: String, CodingKey {
        case openingID = "opening_id"
        case text
        case language
    }
}

/// One of the three dare words Paeonia suggests. Only the partner whose turn it
/// is to write receives these.
package nonisolated struct RemoteStoryDareWord: Codable, Equatable, Identifiable, Sendable {
    package let wordID: String
    package let word: String
    package var language: String?

    package init(wordID: String, word: String, language: String? = nil) {
        self.wordID = wordID
        self.word = word
        self.language = language
    }

    package var id: String { wordID }

    enum CodingKeys: String, CodingKey {
        case wordID = "word_id"
        case word
        case language
    }
}

package nonisolated struct RemoteStoryChainGame: Codable, Equatable, Sendable {
    package let id: UUID
    package let state: StoryChainGameState
    /// The partner who acts next.
    package let turnUserID: UUID
    /// Seeds the suggested openings and words, so they stay the same for the turn.
    package let turnNumber: Int
    package let currentStoryID: UUID?
    package let storyCount: Int
    package let finishedCount: Int
    package let turnStartedAt: Date
    /// Goes up with every change to the game.
    package let version: Int

    package init(
        id: UUID,
        state: StoryChainGameState,
        turnUserID: UUID,
        turnNumber: Int,
        currentStoryID: UUID?,
        storyCount: Int,
        finishedCount: Int,
        turnStartedAt: Date,
        version: Int
    ) {
        self.id = id
        self.state = state
        self.turnUserID = turnUserID
        self.turnNumber = turnNumber
        self.currentStoryID = currentStoryID
        self.storyCount = storyCount
        self.finishedCount = finishedCount
        self.turnStartedAt = turnStartedAt
        self.version = version
    }

    enum CodingKeys: String, CodingKey {
        case id
        case state
        case turnUserID = "turn_user_id"
        case turnNumber = "turn_number"
        case currentStoryID = "current_story_id"
        case storyCount = "story_count"
        case finishedCount = "finished_count"
        case turnStartedAt = "turn_started_at"
        case version
    }
}

package nonisolated struct RemoteStoryLine: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    /// 1 for the first line. The opening is not a line.
    package let number: Int
    package let authorUserID: UUID
    package let text: String
    /// The word this line gave to the next line. Nil when the line gave none.
    package let dareWord: String?
    package let createdAt: Date

    package init(id: UUID, number: Int, authorUserID: UUID, text: String, dareWord: String?, createdAt: Date) {
        self.id = id
        self.number = number
        self.authorUserID = authorUserID
        self.text = text
        self.dareWord = dareWord
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case number
        case authorUserID = "author_user_id"
        case text
        case dareWord = "dare_word"
        case createdAt = "created_at"
    }
}

package nonisolated struct RemoteStoryChainStory: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let storyNumber: Int
    package let starterUserID: UUID
    /// Nil when the starter began with their own line.
    package let openingID: String?
    package let openingText: String?
    package var state: StoryChainStoryState
    /// Oldest first.
    package var lines: [RemoteStoryLine]
    package var lastLineUserID: UUID?
    package var title: String?
    package var titledByUserID: UUID?
    package var finishedAt: Date?
    /// This person has moved past the finished story. Meaningless before it finishes.
    package var seenByMe: Bool
    package let createdAt: Date
    package let updatedAt: Date

    package init(
        id: UUID,
        storyNumber: Int,
        starterUserID: UUID,
        openingID: String?,
        openingText: String?,
        state: StoryChainStoryState,
        lines: [RemoteStoryLine],
        lastLineUserID: UUID? = nil,
        title: String? = nil,
        titledByUserID: UUID? = nil,
        finishedAt: Date? = nil,
        seenByMe: Bool,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.storyNumber = storyNumber
        self.starterUserID = starterUserID
        self.openingID = openingID
        self.openingText = openingText
        self.state = state
        self.lines = lines
        self.lastLineUserID = lastLineUserID
        self.title = title
        self.titledByUserID = titledByUserID
        self.finishedAt = finishedAt
        self.seenByMe = seenByMe
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case storyNumber = "story_number"
        case starterUserID = "starter_user_id"
        case openingID = "opening_id"
        case openingText = "opening_text"
        case state
        case lines
        case lastLineUserID = "last_line_user_id"
        case title
        case titledByUserID = "titled_by_user_id"
        case finishedAt = "finished_at"
        case seenByMe = "seen_by_me"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

/// `storyChain:get_story_chain`: everything the Story Chain screens show.
/// `settings` come from `games:get_game_settings`, not from this query.
package nonisolated struct RemoteStoryChainState: Codable, Equatable, Sendable {
    package let userID: UUID
    package let partnerUserID: UUID?
    package let coupleID: UUID
    /// The server's data epoch (`PAEONIA_DATA_EPOCH`). It changes only after a backup
    /// restore or a hand edit of the games, and then the server's copy wins.
    package let dataEpoch: String
    package let game: RemoteStoryChainGame?
    /// The story with the highest number.
    package var currentStory: RemoteStoryChainStory?
    /// The story before the current one, so a partner who missed a finished
    /// story still sees it after the next one started.
    package var previousStory: RemoteStoryChainStory?
    /// Only the partner who starts the next story, while the game is choosing one.
    package let openingChoices: [RemoteStoryOpening]?
    /// Only the partner whose turn it is to write.
    package let wordChoices: [RemoteStoryDareWord]?

    package init(
        userID: UUID,
        partnerUserID: UUID?,
        coupleID: UUID,
        dataEpoch: String,
        game: RemoteStoryChainGame?,
        currentStory: RemoteStoryChainStory? = nil,
        previousStory: RemoteStoryChainStory? = nil,
        openingChoices: [RemoteStoryOpening]?,
        wordChoices: [RemoteStoryDareWord]?
    ) {
        self.userID = userID
        self.partnerUserID = partnerUserID
        self.coupleID = coupleID
        self.dataEpoch = dataEpoch
        self.game = game
        self.currentStory = currentStory
        self.previousStory = previousStory
        self.openingChoices = openingChoices
        self.wordChoices = wordChoices
    }

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case partnerUserID = "partner_user_id"
        case coupleID = "couple_id"
        case dataEpoch = "data_epoch"
        case game
        case currentStory = "current_story"
        case previousStory = "previous_story"
        case openingChoices = "opening_choices"
        case wordChoices = "word_choices"
    }

    /// This state is behind `other`: the same person and game, and a lower game
    /// version. A state without a game is never older, so a new game replaces it.
    /// The cache keeps the newer state when a late read arrives.
    package func isOlder(than other: RemoteStoryChainState) -> Bool {
        guard userID == other.userID,
              dataEpoch == other.dataEpoch,
              let game,
              let otherGame = other.game,
              game.id == otherGame.id
        else {
            return false
        }
        return game.version < otherGame.version
    }
}

// MARK: - History

/// One finished story in "Our stories".
package nonisolated struct RemoteStoryChainHistoryItem: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let storyNumber: Int
    package let title: String
    package let firstLine: String
    package let lineCount: Int
    package let finishedAt: Date

    package init(id: UUID, storyNumber: Int, title: String, firstLine: String, lineCount: Int, finishedAt: Date) {
        self.id = id
        self.storyNumber = storyNumber
        self.title = title
        self.firstLine = firstLine
        self.lineCount = lineCount
        self.finishedAt = finishedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case storyNumber = "story_number"
        case title
        case firstLine = "first_line"
        case lineCount = "line_count"
        case finishedAt = "finished_at"
    }
}

/// `storyChain:get_story_chain_history`: finished stories, newest first.
package nonisolated struct RemoteStoryChainHistoryPage: Codable, Equatable, Sendable {
    package let stories: [RemoteStoryChainHistoryItem]
    /// Pass this as `p_before_story_number` for the next page. Nil on the last page.
    package let nextBeforeStoryNumber: Int?

    package init(stories: [RemoteStoryChainHistoryItem], nextBeforeStoryNumber: Int?) {
        self.stories = stories
        self.nextBeforeStoryNumber = nextBeforeStoryNumber
    }

    enum CodingKeys: String, CodingKey {
        case stories
        case nextBeforeStoryNumber = "next_before_story_number"
    }
}

// MARK: - Mutation results

// `storyChain:ensure_story_chain_game` returns `RemoteEnsureGameResult`.

package nonisolated struct RemoteStartStoryResult: Decodable, Equatable, Sendable {
    package let storyID: UUID
    package let storyNumber: Int

    package init(storyID: UUID, storyNumber: Int) {
        self.storyID = storyID
        self.storyNumber = storyNumber
    }

    enum CodingKeys: String, CodingKey {
        case storyID = "story_id"
        case storyNumber = "story_number"
    }
}

package nonisolated struct RemoteAddStoryLineResult: Decodable, Equatable, Sendable {
    package let lineID: UUID
    package let number: Int
    /// `titling` after a last line.
    package let storyState: StoryChainStoryState

    package init(lineID: UUID, number: Int, storyState: StoryChainStoryState) {
        self.lineID = lineID
        self.number = number
        self.storyState = storyState
    }

    enum CodingKeys: String, CodingKey {
        case lineID = "line_id"
        case number
        case storyState = "story_state"
    }
}

package nonisolated struct RemoteNameStoryResult: Decodable, Equatable, Sendable {
    package let storyID: UUID
    /// The title after opening the writer's signed value.
    package let title: String

    package init(storyID: UUID, title: String) {
        self.storyID = storyID
        self.title = title
    }

    enum CodingKeys: String, CodingKey {
        case storyID = "story_id"
        case title
    }
}
