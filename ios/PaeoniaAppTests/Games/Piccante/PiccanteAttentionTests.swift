import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct PiccanteAttentionTests {
    private let me = DeveloperGamesFixture.me
    private let partner = DeveloperGamesFixture.partner

    @Test func partnersBiteHandsOverTheTurnWithOnlyATap() throws {
        let game = try #require(DeveloperPiccanteFixture.state(for: .piccanteBiting).game)
        var handedOver = game
        handedOver.bites.append(.init(tile: 5, userID: partner, playAt: DeveloperGamesFixture.now))
        let attention = PiccanteRules.attention(in: handedOver, userID: me)
        #expect(attention.turn != nil)
        #expect(attention.turnWasHeard)
    }

    @Test func partnersHideHandsOverTheTurnWithTheNudge() throws {
        var game = try #require(DeveloperPiccanteFixture.state(for: .piccanteHide).game)
        game.partnerHidden = true
        let attention = PiccanteRules.attention(in: game, userID: me)
        #expect(attention.turn != nil)
        #expect(!attention.turnWasHeard)
    }
}
