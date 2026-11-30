import Foundation
import Testing
@testable import PaeoniaApp

/// A screen tells the partner it is open only while it is the place in front, and a screen that reads
/// the partner's place believes the app's presence over a screen's own room.
@MainActor
struct PresenceFrontTests {
    @Test func aClaimFollowsTheCallCoveringItsGameAndTheGameItsChatIsOver() {
        let front = PresenceFront()
        front.update(.at(.tab(.games)))
        var game: [Bool] = []
        var chat: [Bool] = []
        let gameClaim = front.claim(.place(.game(.guessMySpot))) { game.append($0) }
        let chatClaim = front.claim(.anyPlace) { chat.append($0) }

        front.update(.at(.game(.guessMySpot)))
        let chatOverTheBoard = GameChatSubject(coupleID: UUID(), kind: .guessMySpot)
        front.update(.at(.chat(.game(chatOverTheBoard))))
        front.update(.at(.call))
        front.update(.at(.tab(.us)))
        front.update(.away)

        #expect(game == [false, true, false])
        #expect(chat == [true, false, true, false])
        gameClaim.cancel()
        chatClaim.cancel()
    }

    @Test func aCancelledOrReleasedClaimHearsNothingMore() {
        let front = PresenceFront()
        var heard: [Bool] = []
        let cancelled = front.claim(.place(.drawing)) { heard.append($0) }
        cancelled.cancel()
        _ = front.claim(.place(.drawing)) { heard.append($0) }

        front.update(.at(.drawing))

        #expect(heard == [true, true])
    }

    @Test func theGameCardsBelieveTheAppsPresenceOverTheServersHeartbeat() {
        let overview = RemoteGamesOverview(
            userID: UUID(), partnerUserID: UUID(), coupleID: UUID(), settings: nil,
            presence: [RemoteGamePresence(
                kind: .guessMySpot, myPresent: false, partnerPresent: true, lastInviteAt: nil, lastPlayedAt: nil
            )]
        )

        #expect(GamesViewModel.partnerGames(in: overview, sighting: .unknown) == [.guessMySpot])
        #expect(GamesViewModel.partnerGames(in: overview, sighting: .at(.call)).isEmpty)
        #expect(GamesViewModel.partnerGames(in: overview, sighting: .away).isEmpty)
        #expect(GamesViewModel.partnerGames(in: overview, sighting: .at(.game(.ludo))) == [.ludo])
    }
}
