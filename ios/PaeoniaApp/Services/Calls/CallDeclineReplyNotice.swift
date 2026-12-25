import Foundation
import UserNotifications

/// The quiet notification after the person declined their partner's call in the system's call UI:
/// "Send a reply?", with two ready-made messages and a field to write one. The system's call
/// UI has no reply action for apps (LiveCommunicationKit, iOS 27.3 SDK), so this stands in for
/// it. The messages go to "Just us" through the offline outbox
/// (`NotificationQuickActionHandler`). The engine posts it only for a decline, never after a ring
/// that ran out or an answer on another device.
///
/// It is passive, so it lights no screen and plays no sound. Every button needs an unlocked phone.
/// It follows the Lock Screen detail setting through its category's twin
/// (`PaeoniaNotificationCategory`). It goes away when "Just us" opens, and after ten minutes:
/// while the app runs a task removes it, and otherwise the next foreground does, through
/// `notification_expires_at` (`DeliveredNotifications.reconcile`). The open app shows no banner
/// for it, because "Just us" is one tap away there.
nonisolated enum CallDeclineReplyNotice {
    static let type = "call_declined_reply"
    static let lifetime: TimeInterval = 10 * 60

    /// Posts the notification for the declined call `callID` from `callerUserID`. Does nothing on a
    /// phone that knows no partner, such as after sign-out.
    static func post(callID: UUID, callerUserID: UUID?) async {
        guard CallPartner.cached != nil else { return }
        let identifier = "call-declined-\(callID.uuidString.lowercased())"
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(
                identifier: identifier, content: content(callID: callID, callerUserID: callerUserID), trigger: nil))
        } catch {
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(lifetime))
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
        }
    }

    static func content(callID: UUID, callerUserID: UUID?) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = String(localized: .notificationsCallDeclinedTitle)
        content.body = String(localized: .notificationsCallDeclinedMessage)
        content.interruptionLevel = .passive
        content.categoryIdentifier = PaeoniaNotificationCategory.callDeclined
            .identifier(showsDetails: NotificationLockScreenDetail.isOn)
        content.threadIdentifier = "call-declined"
        content.userInfo = [
            "type": type,
            "call_id": callID.uuidString.lowercased(),
            "route": "chat",
            "deeplink": "paeonia://chat",
            "notification_expires_at": Date.now.addingTimeInterval(lifetime)
                .formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        ]
        content.userInfo["caller_user_id"] = callerUserID?.uuidString.lowercased()
        return content
    }

    /// "Just us" is open, where the person writes what they like.
    static func clear() async {
        await DeliveredNotifications.clear(types: [type])
    }
}

/// Whether the person chose to see details on the Lock Screen, as this phone last read it from
/// the server. A notification the phone posts itself has no server to pick its category, so it
/// reads the choice here. Off until the phone has read the setting once.
nonisolated enum NotificationLockScreenDetail {
    private static let key = "paeonia.notifications.lockScreenDetails"

    static var isOn: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static func remember(_ isOn: Bool) {
        UserDefaults.standard.set(isOn, forKey: key)
    }
}
