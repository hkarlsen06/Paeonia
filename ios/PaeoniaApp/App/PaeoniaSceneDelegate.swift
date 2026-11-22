import OSLog
import UIKit

/// Receives Home Screen quick actions, call backs and the message button of the partner's card in
/// Contacts for the SwiftUI scene. With this delegate in place, iOS hands a call back from the
/// Phone app's Recents, or a call asked of Siri, to the scene delegate and not to SwiftUI's
/// `onContinueUserActivity`, so a call back only opened the app (seen on an iPhone on 2026-11-22).
/// It hands every other activity to the call center, at a cold launch and while the app runs, and
/// `CallBack` knows which ones ask for a call. URLs still reach SwiftUI's `.onOpenURL`.
final class PaeoniaSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let shortcutItem = connectionOptions.shortcutItem {
            _ = CallQuickActions.handle(shortcutItem)
        }
        for activity in connectionOptions.userActivities {
            continueCall(activity, at: "launch")
        }
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        continueCall(userActivity, at: "run")
    }

    private func continueCall(_ activity: NSUserActivity, at moment: String) {
        let type = activity.activityType
        CallStartRequests.log.notice("user activity at \(moment, privacy: .public): type=\(type, privacy: .public)")
        // The message button on the partner's contact card. Paeonia has one chat with the partner.
        if type == Self.sendMessage {
            PaeoniaNotificationRouter.shared.route(.coupleChat)
            return
        }
        CallCenter.shared.continueCall(from: activity)
    }

    private static let sendMessage = "INSendMessageIntent"

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(CallQuickActions.handle(shortcutItem))
    }
}
