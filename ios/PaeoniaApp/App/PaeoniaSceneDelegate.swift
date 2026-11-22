import Intents
import UIKit

/// Receives Home Screen quick actions and call backs for the SwiftUI scene. With this delegate in
/// place, iOS hands a call back from the Phone app's Recents, or a call asked of Siri, to the
/// scene delegate and not to SwiftUI's `onContinueUserActivity`, so a call back only opened the
/// app (seen on an iPhone on 2026-11-22). It handles them here, at a cold launch and while the app
/// runs. URLs still reach SwiftUI's `.onOpenURL`.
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
            continueCall(activity)
        }
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        continueCall(userActivity)
    }

    private func continueCall(_ activity: NSUserActivity) {
        guard activity.activityType == String(describing: INStartCallIntent.self) else { return }
        CallCenter.shared.continueCall(from: activity)
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(CallQuickActions.handle(shortcutItem))
    }
}
