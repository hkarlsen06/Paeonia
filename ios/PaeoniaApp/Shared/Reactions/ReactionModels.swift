import Foundation

/// What an emoji reaction can be on. The raw values are the server's `target_kind`
/// (`REACTION_TARGET_KINDS` in `backend/convex/lib/validators.ts`).
nonisolated enum ReactionTargetKind: String, Codable, CaseIterable, Sendable {
    case dailyAnswer = "daily_answer"
    case threadMessage = "thread_message"
    case story
    case memory
    case widgetDrawing = "widget_drawing"
    case drawAndGuessRound = "draw_and_guess_round"
    case exquisiteCorpseFigure = "exquisite_corpse_figure"
    case storyChainStory = "story_chain_story"
}

/// One thing a reaction can be on: a story, a memory, a drawing, a finished game creation, or an
/// answer or message in a question's chat.
nonisolated struct ReactionTarget: Hashable, Sendable {
    let kind: ReactionTargetKind
    let id: UUID

    static func story(_ id: UUID) -> Self { Self(kind: .story, id: id) }
    static func memory(_ id: UUID) -> Self { Self(kind: .memory, id: id) }
    /// A saved drawing on the widget, named by its revision id.
    static func widgetDrawing(_ revisionID: UUID) -> Self { Self(kind: .widgetDrawing, id: revisionID) }
    static func drawAndGuessRound(_ id: UUID) -> Self { Self(kind: .drawAndGuessRound, id: id) }
    static func exquisiteCorpseFigure(_ id: UUID) -> Self { Self(kind: .exquisiteCorpseFigure, id: id) }
    static func storyChainStory(_ id: UUID) -> Self { Self(kind: .storyChainStory, id: id) }
    static func dailyAnswer(_ id: UUID) -> Self { Self(kind: .dailyAnswer, id: id) }
    static func threadMessage(_ id: UUID) -> Self { Self(kind: .threadMessage, id: id) }
}

/// One person's emoji reaction to a thing. Each person has at most one on each.
nonisolated struct EmojiReaction: Codable, Equatable, Hashable, Sendable {
    let userID: UUID
    let emoji: String

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case emoji
    }
}

/// A reaction with the thing it is on, as `reactions:get_reactions` sends and the cache keeps it.
nonisolated struct ReactionRow: Codable, Equatable, Hashable, Sendable {
    let target: ReactionTarget
    let reaction: EmojiReaction

    init(target: ReactionTarget, reaction: EmojiReaction) {
        self.target = target
        self.reaction = reaction
    }

    private enum CodingKeys: String, CodingKey {
        case kind = "target_kind"
        case id = "target_id"
        case userID = "user_id"
        case emoji
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        target = ReactionTarget(
            kind: try container.decode(ReactionTargetKind.self, forKey: .kind),
            id: try container.decode(UUID.self, forKey: .id)
        )
        reaction = EmojiReaction(
            userID: try container.decode(UUID.self, forKey: .userID),
            emoji: try container.decode(String.self, forKey: .emoji)
        )
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(target.kind, forKey: .kind)
        try container.encode(target.id, forKey: .id)
        try container.encode(reaction.userID, forKey: .userID)
        try container.encode(reaction.emoji, forKey: .emoji)
    }
}

/// A reaction that changed, as `reactions:get_reactions` sends it. A nil emoji means its person took it back.
nonisolated struct ReactionChange: Decodable, Equatable, Sendable {
    let target: ReactionTarget
    let userID: UUID
    let emoji: String?

    init(target: ReactionTarget, userID: UUID, emoji: String?) {
        self.target = target
        self.userID = userID
        self.emoji = emoji
    }

    private enum CodingKeys: String, CodingKey {
        case kind = "target_kind"
        case id = "target_id"
        case userID = "user_id"
        case emoji
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        target = ReactionTarget(
            kind: try container.decode(ReactionTargetKind.self, forKey: .kind),
            id: try container.decode(UUID.self, forKey: .id)
        )
        userID = try container.decode(UUID.self, forKey: .userID)
        emoji = try container.decodeIfPresent(String.self, forKey: .emoji)
    }

    /// `rows` with `changes` applied in order: each replaces its person's reaction on its thing.
    static func applying(_ changes: [ReactionChange], to rows: [ReactionRow]) -> [ReactionRow] {
        var result = rows
        for change in changes {
            result.removeAll { $0.target == change.target && $0.reaction.userID == change.userID }
            if let emoji = change.emoji {
                let reaction = EmojiReaction(userID: change.userID, emoji: emoji)
                result.append(ReactionRow(target: change.target, reaction: reaction))
            }
        }
        return result
    }
}

/// One page of `reactions:get_reactions`: what changed after the cursor the phone sent, oldest first.
nonisolated struct RemoteReactions: Decodable, Equatable, Sendable {
    let coupleID: UUID
    let reactions: [ReactionChange]
    /// Where the next page starts. Nil when the page read nothing, so the phone is up to date.
    let nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case coupleID = "couple_id"
        case reactions
        case nextCursor = "next_cursor"
    }
}

/// The server's `get_reactions` cursor, `updated_at|target_id|user_id|target_kind`, in the terms the live feed
/// needs. The phone passes it back as it came, and reads it only to order cursors and to step back.
nonisolated enum ReactionFeedCursor {
    /// Where the cursor sits in the feed's order, or nil when it does not read as a cursor.
    static func position(_ cursor: String) -> LiveFeedPosition? {
        let parts = cursor.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 4, let date = LiveFeedOverlap.date(fromServerTimestamp: String(parts[0])) else {
            return nil
        }
        return LiveFeedPosition(updatedAt: date, id: "\(parts[1])|\(parts[2])|\(parts[3])")
    }

    /// A cursor `LiveFeedOverlap.window` earlier, so a read from it gets the reactions that changed
    /// just before this one again. Itself when it does not read as a cursor.
    static func rereadingWindow(_ cursor: String) -> String {
        guard let first = cursor.split(separator: "|").first,
              let date = LiveFeedOverlap.date(fromServerTimestamp: String(first))
        else {
            return cursor
        }
        let lowest = LiveFeedOverlap.lowestID.uuidString.lowercased()
        return "\(LiveFeedOverlap.timestamp(date.addingTimeInterval(-LiveFeedOverlap.window)))|\(lowest)|\(lowest)|"
    }

    /// The later of two cursors. A cursor that does not read as one loses to one that does.
    static func later(_ lhs: String?, _ rhs: String?) -> String? {
        guard let lhs, let left = position(lhs) else { return rhs ?? lhs }
        guard let rhs, let right = position(rhs) else { return lhs }
        return right > left ? rhs : lhs
    }
}

/// Who is who, for the words that say who reacted.
nonisolated struct ReactionParticipants: Equatable, Sendable {
    let currentUserID: UUID?
    let partnerName: String
}
