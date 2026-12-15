import Foundation
import UserNotifications

/// Protected alerts arrive with generic copy and do not invoke this extension.
/// A mutable alert from a previous build may still be in transit. Never expose
/// its title, avatar or notification text to the Lock Screen or Siri.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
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
}
