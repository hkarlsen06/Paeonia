import Foundation

// What the Exquisite corpse screens read. Backend functions are
// `exquisiteCorpse:get_exquisite_corpse`, `submit_exquisite_corpse_part`,
// `mark_exquisite_corpse_reveal_seen` and `get_exquisite_corpse_history`. The
// state is cached as JSON, so the types encode as they decode.

/// An idea from the couple's list, such as "a grandma". Ids are text such as
/// `head-grandma`, not UUIDs, because the lists are written by hand.
package nonisolated struct RemoteExquisiteCorpseIdea: Codable, Equatable, Identifiable, Sendable {
    package let id: String
    package let text: String

    package init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

package nonisolated struct RemoteExquisiteCorpsePart: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let partIndex: Int
    package let drawerUserID: UUID
    package let createdAt: Date
    package let stripMediaAssetID: UUID?
    /// Nil until the figure is finished, unless this person drew the part.
    package let drawingMediaAssetID: UUID?
    /// Full authored text is absent until the whole figure is finished. Never use it for a fold strip.
    package var drawingAccessibilityText: String?
    /// Hidden from the partner until the figure is finished.
    package let idea: RemoteExquisiteCorpseIdea?

    package init(
        id: UUID,
        partIndex: Int,
        drawerUserID: UUID,
        createdAt: Date,
        stripMediaAssetID: UUID?,
        drawingMediaAssetID: UUID?,
        drawingAccessibilityText: String? = nil,
        idea: RemoteExquisiteCorpseIdea?
    ) {
        self.id = id
        self.partIndex = partIndex
        self.drawerUserID = drawerUserID
        self.createdAt = createdAt
        self.stripMediaAssetID = stripMediaAssetID
        self.drawingMediaAssetID = drawingMediaAssetID
        self.drawingAccessibilityText = drawingAccessibilityText
        self.idea = idea
    }

    enum CodingKeys: String, CodingKey {
        case id
        case partIndex = "part_index"
        case drawerUserID = "drawer_user_id"
        case createdAt = "created_at"
        case stripMediaAssetID = "strip_media_asset_id"
        case drawingMediaAssetID = "drawing_media_asset_id"
        case drawingAccessibilityText = "drawing_accessibility_text"
        case idea
    }
}

nonisolated extension RemoteExquisiteCorpsePart {
    package var kind: ExquisiteCorpsePartKind? {
        ExquisiteCorpsePartKind(rawValue: partIndex)
    }
}

package nonisolated struct RemoteExquisiteCorpseFigure: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    /// Counts up from 1 for the couple.
    package let number: Int
    package let starterUserID: UUID
    package let createdAt: Date
    package let finishedAt: Date?
    /// Given by the partner who drew the feet when they move past the reveal. Nil
    /// until then.
    package var name: String?
    /// When this person moved past the reveal. The partner's is never sent.
    package let myRevealSeenAt: Date?
    /// By part index. Only the parts this person may see.
    package var parts: [RemoteExquisiteCorpsePart]

    package init(
        id: UUID,
        number: Int,
        starterUserID: UUID,
        createdAt: Date,
        finishedAt: Date?,
        name: String? = nil,
        myRevealSeenAt: Date?,
        parts: [RemoteExquisiteCorpsePart]
    ) {
        self.id = id
        self.number = number
        self.starterUserID = starterUserID
        self.createdAt = createdAt
        self.finishedAt = finishedAt
        self.name = name
        self.myRevealSeenAt = myRevealSeenAt
        self.parts = parts
    }

    enum CodingKeys: String, CodingKey {
        case id
        case number
        case starterUserID = "starter_user_id"
        case createdAt = "created_at"
        case finishedAt = "finished_at"
        case name
        case myRevealSeenAt = "my_reveal_seen_at"
        case parts
    }
}

nonisolated extension RemoteExquisiteCorpseFigure {
    package var isFinished: Bool {
        finishedAt != nil
    }

    package func part(at index: Int) -> RemoteExquisiteCorpsePart? {
        parts.first { $0.partIndex == index }
    }

    /// Who names the creature, or its name once it has one.
    package func naming(for userID: UUID?) -> ExquisiteCorpseNaming {
        if let name { return .named(name) }
        return startsNextFigure(userID) ? .mine : .partners
    }
}

/// Whether a finished creature has its name, and who gives it one. The partner
/// who drew the feet names it before they draw the next head.
package nonisolated enum ExquisiteCorpseNaming: Equatable, Sendable {
    case named(String)
    /// This person drew the feet, so they name it before they move on.
    case mine
    /// The partner drew the feet and names it.
    case partners

    package var name: String? {
        if case let .named(name) = self { name } else { nil }
    }

    /// The name to send with the reveal seen mark: the typed name when this
    /// person names the creature, else nil.
    package func nameToSend(draft: String) -> String? {
        self == .mine ? GameText.title(draft) : nil
    }

    /// Continue works, because the creature needs no name from this person or
    /// they have typed one of 1 to 40 characters.
    package func allowsContinue(draft: String) -> Bool {
        self != .mine || nameToSend(draft: draft) != nil
    }
}

package nonisolated struct RemoteExquisiteCorpseGame: Codable, Equatable, Sendable {
    package let id: UUID
    package let turnUserID: UUID
    package let turnStartedAt: Date
    /// The figure in progress. Nil between figures, when the next head starts a new one.
    package let figureID: UUID?
    /// Of the figure in progress, or of the next one when `figureID` is nil.
    package let figureNumber: Int
    package let partIndex: Int
    package let figuresFinished: Int
    package let version: Int
    package let createdAt: Date
    package let updatedAt: Date

    package init(
        id: UUID,
        turnUserID: UUID,
        turnStartedAt: Date,
        figureID: UUID?,
        figureNumber: Int,
        partIndex: Int,
        figuresFinished: Int,
        version: Int,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.turnUserID = turnUserID
        self.turnStartedAt = turnStartedAt
        self.figureID = figureID
        self.figureNumber = figureNumber
        self.partIndex = partIndex
        self.figuresFinished = figuresFinished
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case turnUserID = "turn_user_id"
        case turnStartedAt = "turn_started_at"
        case figureID = "figure_id"
        case figureNumber = "figure_number"
        case partIndex = "part_index"
        case figuresFinished = "figures_finished"
        case version
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

/// `exquisiteCorpse:get_exquisite_corpse`: everything the game screens show.
package nonisolated struct RemoteExquisiteCorpseState: Codable, Equatable, Sendable {
    package let userID: UUID
    package let partnerUserID: UUID?
    package let coupleID: UUID
    /// The server's data epoch (`PAEONIA_DATA_EPOCH`). It changes only after a backup
    /// restore or a hand edit of the games, and then the server's copy wins.
    package let dataEpoch: String
    package let game: RemoteExquisiteCorpseGame?
    package var currentFigure: RemoteExquisiteCorpseFigure?
    /// Finished figures, newest first, at most 10.
    package var recentFigures: [RemoteExquisiteCorpseFigure]
    /// The deck for the part this person draws next. Empty when it is not their turn.
    package let ideas: [RemoteExquisiteCorpseIdea]

    package init(
        userID: UUID,
        partnerUserID: UUID?,
        coupleID: UUID,
        dataEpoch: String,
        game: RemoteExquisiteCorpseGame?,
        currentFigure: RemoteExquisiteCorpseFigure? = nil,
        recentFigures: [RemoteExquisiteCorpseFigure],
        ideas: [RemoteExquisiteCorpseIdea]
    ) {
        self.userID = userID
        self.partnerUserID = partnerUserID
        self.coupleID = coupleID
        self.dataEpoch = dataEpoch
        self.game = game
        self.currentFigure = currentFigure
        self.recentFigures = recentFigures
        self.ideas = ideas
    }

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case partnerUserID = "partner_user_id"
        case coupleID = "couple_id"
        case dataEpoch = "data_epoch"
        case game
        case currentFigure = "current_figure"
        case recentFigures = "recent_figures"
        case ideas
    }
}

/// `exquisiteCorpse:get_exquisite_corpse_history`: one page of "Our creatures".
package nonisolated struct RemoteExquisiteCorpseHistoryPage: Codable, Equatable, Sendable {
    /// Finished figures, newest first, with every part.
    package let figures: [RemoteExquisiteCorpseFigure]
    /// Ask for this figure number as `before` to get the next page. Nil on the last page.
    package let nextBeforeFigureNumber: Int?

    package init(figures: [RemoteExquisiteCorpseFigure], nextBeforeFigureNumber: Int?) {
        self.figures = figures
        self.nextBeforeFigureNumber = nextBeforeFigureNumber
    }

    enum CodingKeys: String, CodingKey {
        case figures
        case nextBeforeFigureNumber = "next_before_figure_number"
    }
}

/// `exquisiteCorpse:submit_exquisite_corpse_part`.
package nonisolated struct RemoteExquisiteCorpseSubmitPartResult: Decodable, Equatable, Sendable {
    package let figureID: UUID
    package let partID: UUID
    package let partIndex: Int
    package let figureFinished: Bool
    package let createdAt: Date

    package init(figureID: UUID, partID: UUID, partIndex: Int, figureFinished: Bool, createdAt: Date) {
        self.figureID = figureID
        self.partID = partID
        self.partIndex = partIndex
        self.figureFinished = figureFinished
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case figureID = "figure_id"
        case partID = "part_id"
        case partIndex = "part_index"
        case figureFinished = "figure_finished"
        case createdAt = "created_at"
    }
}

/// `exquisiteCorpse:ensure_exquisite_corpse_game`.
package nonisolated struct RemoteExquisiteCorpseEnsureResult: Decodable, Equatable, Sendable {
    package let gameID: UUID
    /// False when the couple's game already existed.
    package let created: Bool

    package init(gameID: UUID, created: Bool) {
        self.gameID = gameID
        self.created = created
    }

    enum CodingKeys: String, CodingKey {
        case gameID = "game_id"
        case created
    }
}

/// `exquisiteCorpse:mark_exquisite_corpse_reveal_seen`.
package nonisolated struct RemoteExquisiteCorpseRevealSeenResult: Decodable, Equatable, Sendable {
    package let figureID: UUID
    /// The first time this person moved past the reveal, also on a repeat call.
    package let revealSeenAt: Date
    /// The creature's name. The first name stays, also when a retry sent another.
    package var name: String?

    package init(figureID: UUID, revealSeenAt: Date, name: String? = nil) {
        self.figureID = figureID
        self.revealSeenAt = revealSeenAt
        self.name = name
    }

    enum CodingKeys: String, CodingKey {
        case figureID = "figure_id"
        case revealSeenAt = "reveal_seen_at"
        case name
    }
}
