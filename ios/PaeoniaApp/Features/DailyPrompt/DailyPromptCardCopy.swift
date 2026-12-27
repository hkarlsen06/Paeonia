import Foundation

/// The words on today's question and on the note that takes its place.
struct DailyPromptCardCopy {
    let state: DailyChallengeCardState
    let partnerName: String
    let prefersPartnerAnswersWhenComplete: Bool

    var isLoading: Bool {
        state.kind == .loading
    }

    /// The question while it is active, otherwise one line about why there is none.
    /// Nil while loading, and once it is answered, when the note has its own words.
    var message: String? {
        switch state.kind {
        case .loading, .complete:
            nil
        case .loadFailed(let failure):
            String(localized: DailyChallengeViewModel.Notice.loadFailed(failure).message)
        case .noChallenge:
            String(localized: .dailyChallengeHomeNoChallengeMessage)
        case let .active(prompt):
            prompt
        }
    }

    /// During loading, the localized loading label sizes the hidden placeholder.
    var messageOrPlaceholder: String {
        message ?? String(localized: .dailyChallengeHomeLoadingTitle)
    }

    var actionTitle: LocalizedStringResource {
        switch state.kind {
        case .loadFailed:
            .commonTryAgain
        case .loading, .active:
            .dailyChallengeOpenButton
        case .noChallenge:
            .dailyChallengeStartButton
        case .complete:
            if showsPartnerAnswersCTA {
                .dailyChallengeAnswerToSeeTheirsButton
            } else if hasUnopenedAnswer {
                .dailyPromptCardSeeAnswerButton(partnerName)
            } else if state.completeFollowUp == .bothAnswered, !state.isOwnAnswerUnsent {
                .dailyChallengeOpenChatButton
            } else {
                .dailyChallengeSeeYourAnswersButton
            }
        }
    }

    /// The partner's answer can be read and this person has not opened it. The card says that it
    /// is there, never what it says.
    var hasUnopenedAnswer: Bool {
        state.kind == .complete && state.completeFollowUp == .bothAnswered && !state.isOwnAnswerUnsent
            && state.exchange == nil && state.hiddenExchange == nil
    }

    /// The partner has written since this person hid the words. The card says that a message came
    /// and nothing of what it says.
    var hasHiddenMessage: Bool {
        state.hiddenExchange?.hasUnreadMessage == true
    }

    /// Whether the complete-state button points at earlier questions the partner
    /// answered and the user can still unlock, instead of today's answers.
    var showsPartnerAnswersCTA: Bool {
        prefersPartnerAnswersWhenComplete && state.completeFollowUp == .earlierQuestionsToAnswer
    }

    /// This person has opened the partner's answer, which is in the chat from then on.
    static func opensChat(_ state: DailyChallengeCardState) -> Bool {
        state.exchange != nil || state.hiddenExchange != nil
    }
}
