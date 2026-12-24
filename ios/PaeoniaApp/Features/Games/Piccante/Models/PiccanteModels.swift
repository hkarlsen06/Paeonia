import Foundation

package nonisolated enum PiccantePhase: String, Codable, Sendable { case choosing, hiding, biting, finished }

package nonisolated struct PiccanteBite: Codable, Equatable, Sendable {
    package let tile: Int
    package let userID: UUID
    package let playAt: Date

    package init(tile: Int, userID: UUID, playAt: Date) {
        self.tile = tile
        self.userID = userID
        self.playAt = playAt
    }
    enum CodingKeys: String, CodingKey {
        case tile
        case playAt = "play_at"
        case userID = "user_id"
    }
}

package nonisolated struct PiccanteChili: Codable, Equatable, Sendable {
    package let tile: Int
    package let userID: UUID
    package let note: String?

    package init(tile: Int, userID: UUID, note: String?) {
        self.tile = tile
        self.userID = userID
        self.note = note
    }
    enum CodingKeys: String, CodingKey {
        case tile, note
        case userID = "user_id"
    }
}

package nonisolated struct PiccanteSniff: Codable, Equatable, Sendable {
    package let tile: Int
    package let hasChili: Bool

    package init(tile: Int, hasChili: Bool) {
        self.tile = tile
        self.hasChili = hasChili
    }

    enum CodingKeys: String, CodingKey {
        case tile
        case hasChili = "has_chili"
    }
}

/// An encrypted bite waits until a phone sends both hiders' openings for its tile. The revealed
/// game carries them here (`SecretGameProtection`), so either phone can settle the bite.
package nonisolated struct PiccanteBiteSettlement: Codable, Equatable, Sendable {
    package struct Opening: Codable, Equatable, Sendable {
        package let userID: UUID
        package let chili: Bool
        package let salt: String
        enum CodingKeys: String, CodingKey {
            case chili, salt
            case userID = "user_id"
        }
    }
    package let tile: Int
    package let openings: [Opening]
}

package nonisolated struct RemotePiccanteGame: Codable, Equatable, Sendable, Identifiable {
    package let id: UUID
    package var gameNumber: Int
    package var version: Int
    package var starterUserID: UUID
    package var turnUserID: UUID?
    package var phase: PiccantePhase
    package var size: Int?
    package var myChili: Int?
    package var myNote: String?
    package var partnerHidden: Bool
    package var mySniff: PiccanteSniff?
    package var bites: [PiccanteBite]
    package var chilis: [PiccanteChili]
    package var winnerUserID: UUID?
    package var loserUserID: UUID?
    package var myWins: Int
    package var partnerWins: Int
    package var gamesFinished: Int
    package var startedAt: Date
    package var finishedAt: Date?
    package var resolution: PiccanteBiteSettlement?

    package init(
        id: UUID,
        gameNumber: Int,
        version: Int,
        starterUserID: UUID,
        turnUserID: UUID? = nil,
        phase: PiccantePhase,
        size: Int? = nil,
        myChili: Int? = nil,
        myNote: String? = nil,
        partnerHidden: Bool,
        mySniff: PiccanteSniff? = nil,
        bites: [PiccanteBite],
        chilis: [PiccanteChili],
        winnerUserID: UUID? = nil,
        loserUserID: UUID? = nil,
        myWins: Int,
        partnerWins: Int,
        gamesFinished: Int,
        startedAt: Date,
        finishedAt: Date? = nil,
        resolution: PiccanteBiteSettlement? = nil
    ) {
        self.id = id
        self.gameNumber = gameNumber
        self.version = version
        self.starterUserID = starterUserID
        self.turnUserID = turnUserID
        self.phase = phase
        self.size = size
        self.myChili = myChili
        self.myNote = myNote
        self.partnerHidden = partnerHidden
        self.mySniff = mySniff
        self.bites = bites
        self.chilis = chilis
        self.winnerUserID = winnerUserID
        self.loserUserID = loserUserID
        self.myWins = myWins
        self.partnerWins = partnerWins
        self.gamesFinished = gamesFinished
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.resolution = resolution
    }

    enum CodingKeys: String, CodingKey {
        case id, version, phase, size, bites, chilis, resolution
        case gameNumber = "game_number"
        case starterUserID = "starter_user_id"
        case turnUserID = "turn_user_id"
        case myChili = "my_chili"
        case myNote = "my_note"
        case partnerHidden = "partner_hidden"
        case mySniff = "my_sniff"
        case winnerUserID = "winner_user_id"
        case loserUserID = "loser_user_id"
        case myWins = "my_wins"
        case partnerWins = "partner_wins"
        case gamesFinished = "games_finished"
        case startedAt = "started_at"
        case finishedAt = "finished_at"
    }
}

package nonisolated struct RemotePiccanteState: Codable, Equatable, Sendable {
    package let userID: UUID
    package let coupleID: UUID
    package let partnerUserID: UUID
    package let dataEpoch: String
    package var game: RemotePiccanteGame?
    package var unseenResult: RemotePiccanteGame?

    package init(
        userID: UUID,
        coupleID: UUID,
        partnerUserID: UUID,
        dataEpoch: String,
        game: RemotePiccanteGame? = nil,
        unseenResult: RemotePiccanteGame? = nil
    ) {
        self.userID = userID
        self.coupleID = coupleID
        self.partnerUserID = partnerUserID
        self.dataEpoch = dataEpoch
        self.game = game
        self.unseenResult = unseenResult
    }

    enum CodingKeys: String, CodingKey {
        case game
        case userID = "user_id"
        case coupleID = "couple_id"
        case partnerUserID = "partner_user_id"
        case dataEpoch = "data_epoch"
        case unseenResult = "unseen_result"
    }
    package func isOlder(than other: Self) -> Bool {
        guard dataEpoch == other.dataEpoch, game?.id == other.game?.id else { return false }
        return (game?.version ?? 0) < (other.game?.version ?? 0)
    }
}

nonisolated extension RemotePiccanteGame {
    package func preview(hidingResult: Bool) -> Self {
        guard phase == .finished, hidingResult else { return self }
        var box = self
        box.phase = .biting
        box.bites = Array(bites.dropLast())
        box.chilis = []
        box.myChili = nil
        box.myNote = nil
        box.mySniff = nil
        box.resolution = nil
        box.winnerUserID = nil
        box.loserUserID = nil
        return box
    }
}
