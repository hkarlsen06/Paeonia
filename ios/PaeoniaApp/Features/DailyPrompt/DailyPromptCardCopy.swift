import Foundation

/// The words on the daily question card, shared by the picture card and the short card.
struct DailyPromptCardCopy {
    let state: DailyChallengeCardState
    /// The partner's display name, in the title and the line under it.
    let partnerName: String
    let prefersPartnerAnswersWhenComplete: Bool

    var isLoading: Bool {
        state.kind == .loading
    }

    var title: LocalizedStringResource {
        switch state.kind {
        case .loadFailed:
            .dailyChallengeLoadFailedTitle
        case .loading, .noChallenge:
            .dailyChallengeHomeNoChallengeTitle
        case .active:
            state.hasPartnerAnsweredToday
                ? .dailyChallengeHomePartnerAnsweredTitle(partnerName) : .dailyChallengeHomeActiveTitle
        case .complete:
            state.completeFollowUp == .bothAnswered
                ? .dailyChallengeHomePartnerAnsweredTitle(partnerName) : .dailyPromptCardYouAnsweredTitle
        }
    }

    /// The question while it is active, otherwise one line about what happens next.
    /// Nil while loading.
    var message: String? {
        switch state.kind {
        case .loading:
            nil
        case .loadFailed(let failure):
            String(localized: DailyChallengeViewModel.Notice.loadFailed(failure).message)
        case .noChallenge:
            String(localized: .dailyChallengeHomeNoChallengeMessage)
        case let .active(prompt):
            prompt
        case .complete:
            switch state.completeFollowUp {
            case .earlierQuestionsToAnswer:
                String(localized: .dailyChallengeHomeCompletePartnerAnsweredMessage(partnerName))
            case .waitingForPartner:
                // Their part is still to come; say what happens next.
                String(localized: .dailyChallengeHomeCompleteWaitingMessage(partnerName))
            case .bothAnswered:
                if state.isOwnAnswerUnsent {
                    String(localized: .dailyPromptCardYoursNotSentMessage)
                } else if hasHiddenMessage {
                    String(localized: .homeUnreadChatsHiddenPreview)
                } else {
                    state.todayPrompt
                }
            }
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
                // The picture card waits for its seal to break, and the answer is already open.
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

    /// Once today's question is answered the button only reviews answers, so it drops
    /// to the neutral style, unless an answer from the partner waits.
    var isReviewAction: Bool {
        state.kind == .complete && !showsPartnerAnswersCTA && !hasUnopenedAnswer
    }

    /// This person has opened the partner's answer, which is in the chat from then on.
    static func opensChat(_ state: DailyChallengeCardState) -> Bool {
        state.exchange != nil || state.hiddenExchange != nil
    }

    /// Nothing waits for this person until the partner answers, so the row itself opens their
    /// answer, with a chevron instead of a button that would outweigh everything below it.
    var waitsForPartner: Bool {
        isReviewAction && state.completeFollowUp == .waitingForPartner
    }
}
