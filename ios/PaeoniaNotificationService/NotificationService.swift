import Foundation
import UserNotifications

/// Alerts arrive with generic copy. Only a push for someone who asked to see their partner's name
/// invokes this extension, which puts the name in on the phone.
/// A mutable alert from a previous build may still be in transit. Never expose
/// its title, avatar or notification text to the Lock Screen or Siri.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        if request.content.userInfo[NotificationPartnerName.payloadKey] as? Bool == true {
            contentHandler(Self.namingPartner(in: request.content))
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "Paeonia"
        content.badge = request.content.badge
        content.interruptionLevel = request.content.interruptionLevel
        content.sound = request.content.sound == nil ? nil : .default
        let info = request.content.userInfo
        switch info["type"] as? String {
        case "widget_updated":
            content.userInfo = ["type": "widget_updated", "route": "widget", "deeplink": "paeonia://widget/drawing"]
            content.threadIdentifier = "widget"
            content.categoryIdentifier = "drawing"
        case "thread_message_sent":
            content.userInfo = ["type": "thread_message_sent"]
            if info["route"] as? String == "chat" {
                content.userInfo["route"] = "chat"
                content.userInfo["deeplink"] = "paeonia://chat"
            }
            content.threadIdentifier = "chat"
            content.categoryIdentifier = "message"
        default:
            contentHandler(content)
            return
        }
        for field in ["thread_id", "message_id", "couple_id", "memory_id", "story_id", "revision_id", "question_id"] {
            if let value = info[field] as? String, let id = UUID(uuidString: value) {
                content.userInfo[field] = id.uuidString.lowercased()
            }
        }
        contentHandler(content)
    }

    /// The server's own alert with the partner's name in it. Without a stored name it stays as it is.
    private static func namingPartner(in content: UNNotificationContent) -> UNNotificationContent {
        guard let name = NotificationPartnerName.read(from: NotificationPartnerName.fileURL),
              let named = content.mutableCopy() as? UNMutableNotificationContent else { return content }
        named.title = NotificationPartnerName.naming(content.title, with: name)
        named.body = NotificationPartnerName.naming(content.body, with: name)
        return named
    }
}
