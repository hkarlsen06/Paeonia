import Foundation
import UserNotifications

/// The notification after the person answered the partner's call outside the app, such as on the
/// Lock Screen, with the microphone already refused. iOS can't ask there, so the answer fails, and
/// without this the person would see the call stop with no reason. A tap opens Paeonia's page in
/// Settings (`PaeoniaAppDelegate`). The open app shows no banner for it, because its call screen
/// already says so with Open Settings.
nonisolated enum CallMicrophoneNotice {
    static let type = "call_microphone_denied"

    static func post() async {
        guard let partner = CallPartner.cached else { return }
        let ring = CallPartner.lastRing
        let name = ring?.userID == partner.userID ? ring?.name ?? partner.name : partner.name
        let content = UNMutableNotificationContent()
        content.title = String(localized: .notificationsCallMicrophoneTitle(name))
        content.body = String(localized: .notificationsCallMicrophoneMessage)
        content.threadIdentifier = "call-microphone"
        content.userInfo = ["type": type]
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: type, content: content, trigger: nil))
    }
}
