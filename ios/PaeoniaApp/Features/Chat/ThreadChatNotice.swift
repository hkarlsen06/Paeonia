import SwiftUI

extension View {
    func dismissResolvedChatBanners(for model: ThreadChatViewModel, in center: PaeoniaBannerCenter) -> some View {
        onChange(of: model.hasReadStore && !model.hasFailedDelivery, initial: true) { _, resolved in
            if resolved { center.dismiss(for: .chatDelivery(model.subject)) }
        }
        .onChange(of: model.editTarget?.id) {
            center.dismiss(for: .chatEdit(model.subject))
        }
        .onChange(of: model.newestDeliveredMessage != nil, initial: true) { _, loaded in
            if loaded { center.dismiss(for: .chatLoad(model.subject)) }
        }
    }
}

extension ThreadChatViewModel {
    func takeNotice() -> Notice? {
        defer { notice = nil }
        switch notice {
        case .deliveryFailed where !hasFailedDelivery: return nil
        case .loadFailed where newestDeliveredMessage != nil: return nil
        case .editFailed where editTarget == nil: return nil
        default: return notice
        }
    }
}

extension ThreadChatViewModel.Notice {
    func show(in center: PaeoniaBannerCenter, for subject: ThreadChatSubject) {
        let timing: PaeoniaBannerTiming = switch self {
        case let .loadFailed(failure), let .editFailed(failure), let .reactionFailed(failure): .forFailure(failure)
        default: .standard
        }
        let source: PaeoniaBannerSource? = switch self {
        case .deliveryFailed: .chatDelivery(subject)
        case .editFailed: .chatEdit(subject)
        case .loadFailed: .chatLoad(subject)
        default: nil
        }
        center.show(
            .error(title: String(localized: title), message: String(localized: message), timing: timing),
            for: source
        )
    }

    var title: LocalizedStringResource {
        switch self {
        case .loadFailed: .dailyChatErrorLoadTitle
        case .sendFailed: .dailyChatErrorSendTitle
        case .deliveryFailed: .dailyChatErrorDeliveryTitle
        case .messageTooLong: .dailyChatErrorTooLongTitle
        case .unavailable: .dailyChatErrorUnavailableTitle
        case .voiceFailed: .dailyChatErrorVoiceTitle
        case .voiceDraftReadFailed: .chatPhotoDraftReadFailedTitle
        case .voiceDraftSaveFailed: .chatPhotoDraftSaveFailedTitle
        case .attachmentsFailed: .dailyChatErrorSendTitle
        case .draftMediaMissing: .chatAttachmentDraftVideoMissingTitle
        case .photoDraftReadFailed: .chatPhotoDraftReadFailedTitle
        case .photoDraftSaveFailed: .chatPhotoDraftSaveFailedTitle
        case .editFailed: .dailyChatErrorEditTitle
        case .editWindowClosed: .dailyChatErrorEditClosedTitle
        case .reactionFailed: .reactionsErrorTitle
        case .deleteFailed: .dailyChatErrorDeleteTitle
        case .deleteWaiting: .dailyChatErrorDeleteWaitingTitle
        case .viewOnceGone: .chatViewOnceGoneTitle
        case .viewOnceFailed: .chatViewOnceFailedTitle
        }
    }

    var message: LocalizedStringResource {
        switch self {
        // Only a phone without a connection is told to check it.
        case .loadFailed(let failure):
            failure == .offline ? .commonOfflineMessage : .commonLoadFailedMessage
        case .sendFailed: .dailyChatErrorSendMessage
        case .deliveryFailed: .dailyChatErrorDeliveryMessage
        case .messageTooLong: .dailyChatErrorTooLongMessage
        case .unavailable: .dailyChatErrorUnavailableMessage
        case .voiceFailed: .dailyChatErrorVoiceMessage
        case .voiceDraftReadFailed: .chatVoiceDraftRestoreFailed
        case .voiceDraftSaveFailed: .chatVoiceDraftSaveFailedMessage
        case .attachmentsFailed: .dailyChatErrorAttachmentsMessage
        case .draftMediaMissing: .chatAttachmentDraftVideoMissingMessage
        case .photoDraftReadFailed: .chatPhotoDraftReadFailedMessage
        case .photoDraftSaveFailed: .chatPhotoDraftSaveFailedMessage
        case .editFailed(let failure):
            failure == .offline ? .dailyChatErrorEditMessage : .dailyChatErrorEditFailedMessage
        case .editWindowClosed: .dailyChatErrorEditClosedMessage
        case .reactionFailed(let failure):
            failure == .offline ? .commonOfflineMessage : .reactionsErrorFailed
        case .deleteFailed: .dailyChatErrorDeleteMessage
        case .deleteWaiting: .dailyChatErrorDeleteWaitingMessage
        case .viewOnceGone: .chatViewOnceGoneMessage
        case .viewOnceFailed: .dailyChatErrorDeleteMessage
        }
    }
}
