import Foundation
import Observation

/// Opens the question's own chat over Us from the question card. Reacting, writing, sending and
/// reading all stay the chat's.
@Observable
final class DailyReplyModel {
    struct OpenChat: Identifiable, Equatable {
        let question: DailyChallengeQuestion
        var id: UUID { question.id }
    }

    let dailyChallenge: DailyChallengeViewModel
    private(set) var openChat: OpenChat?
    @ObservationIgnored private var opening: Task<Void, Never>?

    init(dailyChallenge: DailyChallengeViewModel) {
        self.dailyChallenge = dailyChallenge
    }

    /// Reads the chat first, so it is complete when it slides up.
    func open() {
        guard opening == nil, openChat == nil, let today = dailyChallenge.snapshot.todayQuestion else { return }
        opening = Task {
            await dailyChallenge.prepareChat(for: today)
            guard !Task.isCancelled else { return }
            opening = nil
            openChat = OpenChat(question: today)
        }
    }

    /// Also stops a chat that is still opening, or it would slide up over what the person went to
    /// instead. True when a chat was open.
    @discardableResult
    func close() -> Bool {
        opening?.cancel()
        opening = nil
        guard openChat != nil else { return false }
        openChat = nil
        Task { await dailyChallenge.keepReactionsFromClosedChat() }
        return true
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
