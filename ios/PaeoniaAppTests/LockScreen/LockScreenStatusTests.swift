import Foundation
import Testing
@testable import PaeoniaApp

struct LockScreenStatusTests {
    typealias Support = LockScreenTestSupport

    @Test func streakFlagsResetWhenTheCoupleDayEnds() {
        let end = Date(timeIntervalSince1970: 1_792_274_400)
        let snapshot = Support.snapshot(
            coupleDayEndsAt: end,
            streak: .init(currentCount: 7, meActiveToday: true, partnerActiveToday: true)
        )

        let before = LockScreenStreak(snapshot, at: end.addingTimeInterval(-1))
        #expect(before?.ring == .both)
        #expect(before?.count == 7)

        let after = LockScreenStreak(snapshot, at: end)
        #expect(after?.ring == .neither)
        #expect(after?.count == 7)
    }

    /// A snapshot saved from a server that still sent when the streak rests reads as any other.
    @Test func aSavedStreakWithTheServersOldRestStillNeedsBothPartners() throws {
        let data = Data(
            #"""
            {"current_count":7,"me_active_today":false,"partner_active_today":true,
            "rest_starts_at":"2026-11-10T07:00:00.000Z","rest_ends_at":"2026-11-13T07:00:00.000Z"}
            """#.utf8
        )
        let streak = try PaeoniaConvexClient.decoder.decode(LockScreenSnapshot.Streak.self, from: data)
        let end = Date(timeIntervalSince1970: 1_794_177_000)
        let snapshot = Support.snapshot(coupleDayEndsAt: end, streak: streak)

        #expect(LockScreenStreak(snapshot, at: end.addingTimeInterval(-60))?.ring == .partner)
        #expect(LockScreenStreak(snapshot, at: end.addingTimeInterval(-60))?.count == 7)
    }

    @Test func questionAnswersResetWhenTheCoupleDayEnds() {
        let end = Date(timeIntervalSince1970: 1_792_274_400)
        let snapshot = Support.snapshot(
            coupleDayEndsAt: end,
            question: .init(meAnswered: true, partnerAnswered: true)
        )

        #expect(LockScreenQuestionState(snapshot, at: end.addingTimeInterval(-1)) == .bothAnswered)
        #expect(LockScreenQuestionState(snapshot, at: end) == .waiting)
        #expect(LockScreenQuestionState(Support.snapshot(), at: end) == nil)
    }

    @Test func questionWithoutACoupleDayNeverResets() {
        let snapshot = Support.snapshot(question: .init(meAnswered: true, partnerAnswered: false))
        #expect(LockScreenQuestionState(snapshot, at: .distantFuture) == .waitingForPartner)
    }

    @Test func gamePathMatchesTheAppsDeepLinkRoute() throws {
        let move = LockScreenYourMove(.init(myTurnCount: 1, firstMyTurnKind: GameKind.connectFour.rawValue))
        let path = try #require(move.gamePath)
        let url = try #require(URL(string: "paeonia://games/\(path)"))
        #expect(PaeoniaDeepLink(url) == .game(.connectFour))
    }
}
