import Foundation
import Observation

/// What the notes on Us do with today's chat: open it, hide its words, show them and keep them fresh.
/// Reacting, writing, sending and reading all stay the chat's.
@Observable
final class DailyReplyModel {
    let dailyChallenge: DailyChallengeViewModel
    /// Slides the chat in over Us.
    @ObservationIgnored var openChat: () -> Void = {}

    init(dailyChallenge: DailyChallengeViewModel) {
        self.dailyChallenge = dailyChallenge
    }

    func hideUntilTomorrow() {
        dailyChallenge.hideTodayExchange()
    }

    func showHiddenWords() {
        dailyChallenge.showTodayExchange()
    }

    /// The words came into view on Us.
    func refresh() async {
        dailyChallenge.hidingTipShown()
        await dailyChallenge.refreshTodayChat()
    }
}
