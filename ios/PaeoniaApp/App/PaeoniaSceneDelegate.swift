import UIKit

/// Receives Home Screen quick actions for the SwiftUI scene. It leaves URLs and user activities
/// unimplemented so SwiftUI keeps routing them to `.onOpenURL` and `.onContinueUserActivity`.
final class PaeoniaSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let shortcutItem = connectionOptions.shortcutItem {
            _ = CallQuickActions.handle(shortcutItem)
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(CallQuickActions.handle(shortcutItem))
    }
}
