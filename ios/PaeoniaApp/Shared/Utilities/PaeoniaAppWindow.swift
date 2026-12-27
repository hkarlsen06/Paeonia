import UIKit

/// The app's own window and what is presented over its screens.
@MainActor
enum PaeoniaAppWindow {
    /// The app's window is the one at the normal level. The call overlay and the app lock's cover
    /// sit above it, and either may be the key window.
    static var window: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.windows.first { $0.windowLevel == .normal } }
            .first
    }

    static var rootViewController: UIViewController? {
        window?.rootViewController
    }

    /// The app's screens within `frame`, in window coordinates, or nil when the window could not
    /// be drawn whole. They are as the screen last showed them, or with `afterChanges`, as they
    /// are now: a cover that just closed may still show on the screen after a stall.
    static func snapshot(of frame: CGRect, afterChanges: Bool = false) -> UIImage? {
        guard frame.width > 0, frame.height > 0, let window else { return nil }
        var drewWhole = false
        let image = UIGraphicsImageRenderer(bounds: frame).image { _ in
            drewWhole = window.drawHierarchy(in: window.bounds, afterScreenUpdates: afterChanges)
        }
        return drewWhole ? image : nil
    }

    /// The radius of the window's corners: the screen's own on an iPhone, and the window's on an
    /// iPad. A view that fills the window with container-concentric corners reports it.
    static var cornerRadius: CGFloat {
        guard let window else { return 0 }
        let probe = UIView(frame: window.bounds)
        probe.cornerConfiguration = .corners(radius: .containerConcentric())
        window.addSubview(probe)
        defer { probe.removeFromSuperview() }
        probe.layoutIfNeeded()
        return probe.effectiveRadius(corner: .topLeft)
    }

    /// The sheets, covers and alerts over the app's screens, the lowest first.
    static var presentedControllers: some Sequence<UIViewController> {
        sequence(state: rootViewController) { controller in
            controller = controller?.presentedViewController
            return controller
        }
    }

    /// A sheet, cover or alert is over the app's screens.
    static var isCovered: Bool {
        rootViewController?.presentedViewController != nil
    }

    /// UIKit says that a sheet, cover or alert starts to open, starts to close, or has closed only
    /// in these undocumented notifications. Their object is its view controller.
    static let coverWillOpen = Notification.Name("UIPresentationControllerPresentationTransitionWillBeginNotification")
    static let coverWillClose = Notification.Name("UIPresentationControllerDismissalTransitionWillBeginNotification")
    static let coverDidClose = Notification.Name("UIPresentationControllerDismissalTransitionDidEndNotification")

    /// UIKit says that a screen starts to push or pop, has finished, or stays after a swipe back was
    /// let go, only in these undocumented notifications. Their object is the navigation controller.
    static let screenWillShow = Notification.Name("UINavigationControllerWillShowViewControllerNotification")
    static let screenDidShow = Notification.Name("UINavigationControllerDidShowViewControllerNotification")
    static let screenDidCancel =
        Notification.Name("UINavigationControllerDidCancelShowingViewControllerNotification")

    /// The navigation that `notification` is about, when it is one of the app's tabs and not a sheet's
    /// or a game chat's, which lies over the tab's own.
    static func tabNavigation(in notification: Notification) -> UINavigationController? {
        guard let navigation = notification.object as? UINavigationController, let window,
              let tabs = navigation.tabBarController, tabs.viewIfLoaded?.window === window else { return nil }
        // SwiftUI's tabs aren't in `viewControllers`.
        let tab = sequence(first: navigation as UIViewController, next: \.parent).first { $0.parent === tabs }
        return tab.flatMap(firstNavigation) === navigation ? navigation : nil
    }

    private static func firstNavigation(in controller: UIViewController) -> UINavigationController? {
        if let navigation = controller as? UINavigationController { return navigation }
        return controller.children.lazy.compactMap { firstNavigation(in: $0) }.first
    }

    /// The sheet, cover or alert that `notification` is about, when it is over the app's screens.
    static func cover(in notification: Notification) -> UIViewController? {
        guard let cover = notification.object as? UIViewController,
              cover.presentingViewController?.viewIfLoaded?.window === window
        else { return nil }
        return cover
    }
}
