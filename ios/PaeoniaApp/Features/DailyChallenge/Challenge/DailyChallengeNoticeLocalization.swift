import Foundation

extension DailyChallengeViewModel.Notice {
    var banner: PaeoniaBannerContent {
        let timing: PaeoniaBannerTiming = switch self {
        case let .loadFailed(failure), let .startFailed(failure), let .shuffleFailed(failure): .forFailure(failure)
        default: .standard
        }
        return .error(title: String(localized: title), message: String(localized: message), timing: timing)
    }

    var title: LocalizedStringResource {
        switch self {
        case .loadFailed:
            .dailyChallengeLoadFailedTitle
        case .startFailed:
            .dailyChallengeStartFailedTitle
        case .submitFailed:
            .dailyChallengeSubmitFailedTitle
        case .emptyAnswer:
            .dailyChallengeEmptyAnswerTitle
        case .shuffleLimitReached:
            .dailyChallengeShuffleLimitTitle
        case .partnerIsAnswering:
            .dailyChallengeShuffleBlockedTitle
        case .shuffleFailed:
            .dailyChallengeShuffleFailedTitle
        case .photoFailed:
            .dailyChallengePhotoFailedTitle
        case .voiceFailed:
            .dailyChallengeVoiceFailedTitle
        case .dayEnded:
            .dailyChallengeDayEndedTitle
        }
    }

    var message: LocalizedStringResource {
        switch self {
        // Only a phone without a connection is told to check it.
        case .loadFailed(let failure):
            failure == .offline ? .dailyChallengeLoadFailedMessage : .commonLoadFailedMessage
        case .startFailed(let failure):
            failure == .offline ? .dailyChallengeStartFailedMessage : .commonActionFailedMessage
        case .submitFailed:
            .dailyChallengeSubmitFailedMessage
        case .emptyAnswer:
            .dailyChallengeEmptyAnswerMessage
        case .shuffleLimitReached:
            .dailyChallengeShuffleLimitMessage
        case .partnerIsAnswering(let partnerName):
            .dailyChallengeShuffleBlockedMessage(partnerName)
        case .shuffleFailed(let failure):
            failure == .offline ? .dailyChallengeShuffleFailedMessage : .commonActionFailedMessage
        case .photoFailed:
            .dailyChallengePhotoFailedMessage
        case .voiceFailed:
            .dailyChallengeVoiceFailedMessage
        case .dayEnded:
            .dailyChallengeDayEndedMessage
        }
    }
}
