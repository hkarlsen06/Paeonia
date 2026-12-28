import Foundation

/// The operation or state a banner describes. A successful retry clears only its own error.
enum PaeoniaBannerSource: Equatable {
    case news, partnerContent
    case sessionEnded, onboarding, acknowledgeRelationship
    case pairingCode, pairingInvite, pairingShare, restoreRequest, waitingLetter
    case paywallProducts, paywallPurchase, leaveRelationship
    case firstQuestionLoad, firstQuestionSave, questionTime
    case appLock, locationPermission, avatarDecoration, batterySharing, presenceSharing, partnerContact
    case paywallLocation, partnerContactAccess, privacyRequestsLoad
    case dataExportLoad, dataExportRequest, dataExportDownload, dataExportDelete
    case encryptionCode, encryptionUnavailable, encryptionRevoked
    case mailComposer, widgetDrawingSave, storyPost, openDailyChat, firstSteps, waitingForAnswer
    case chatDelivery(ThreadChatSubject), chatEdit(ThreadChatSubject), chatLoad(ThreadChatSubject)
    case boardMark, cameraSend, cameraPhoto
    case notificationSetting(NotificationSetting)
}
