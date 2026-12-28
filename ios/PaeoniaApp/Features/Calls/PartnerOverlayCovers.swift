import SwiftUI
import UIKit

/// What is presented over the app's screens, as the partner's avatar and the call bubble need to
/// know it: the sheet or cover that is the front screen now, and the pop-up over it. It also reads
/// the bar of a screen pushed in the front tab.
@MainActor
struct PartnerOverlayCovers {
    /// A sheet or cover that takes the screen's place.
    nonisolated struct Screen: Equatable {
        let id: ObjectIdentifier
        let frame: CGRect
        let bar: Bar?
    }

    /// The row of buttons in a navigation bar.
    nonisolated struct Bar: Equatable {
        let row: CGRect
        /// The sides of the row with room for the avatar.
        let openEdges: HorizontalEdge.Set

        /// Where a button at `edge` would sit, when that side has none.
        func slot(at edge: HorizontalEdge) -> CGRect? {
            guard openEdges.contains(HorizontalEdge.Set(edge)) else { return nil }
            let side = row.height
            return CGRect(x: edge == .leading ? row.minX : row.maxX - side, y: row.minY, width: side, height: side)
        }
    }

    private(set) var screen: Screen?
    /// What `screen` describes.
    private(set) var front: UIViewController?
    /// A menu, popover, dialog or alert. The screen under it stays where it is.
    private(set) var popup: CGRect?
    /// The covers that are up and stay up, the lowest first.
    private(set) var ids: [ObjectIdentifier] = []

    /// `opening` may not be in the chain yet. `closing` and what is over it no longer count.
    init(opening: UIViewController?, closing: UIViewController?) {
        var controllers = Array(PaeoniaAppWindow.presentedControllers)
        if let opening, !controllers.contains(opening) { controllers.append(opening) }
        if let closing, let index = controllers.firstIndex(of: closing) { controllers.removeSubrange(index...) }
        ids = controllers.map(ObjectIdentifier.init)
        let front = controllers.lastIndex { !Self.isPopup($0) }
        screen = front.map { Self.screen(controllers[$0]) }
        self.front = front.map { controllers[$0] }
        popup = controllers.suffix(from: front.map { $0 + 1 } ?? 0).compactMap(Self.popupFrame).last
    }

    private static func isPopup(_ controller: UIViewController) -> Bool {
        if controller is UIAlertController { return true }
        guard let presentation = controller.presentationController else { return false }
        if presentation is UIPopoverPresentationController { return true }
        if presentation is UISheetPresentationController { return false }
        // UIKit presents a menu as a controller the size of the button that opened it.
        guard let container = presentation.containerView else { return false }
        return presentation.frameOfPresentedViewInContainerView.width < container.bounds.width * 0.9
    }

    private static func popupFrame(_ controller: UIViewController) -> CGRect? {
        if controller is UIAlertController {
            return controller.viewIfLoaded.map { $0.convert($0.bounds, to: nil) }
        }
        if let popover = controller.presentationController as? UIPopoverPresentationController {
            return frame(of: popover)
        }
        // A menu draws in a view of its own in the window, as a list with the menu's background around it.
        let list = PaeoniaAppWindow.window?.subviews.last.flatMap(menuList)
        return list?.superview.map { $0.convert($0.bounds, to: nil) }
    }

    private static func menuList(in view: UIView) -> UICollectionView? {
        if let list = view as? UICollectionView { return list }
        return view.subviews.lazy.compactMap { menuList(in: $0) }.first
    }

    private static func frame(of presentation: UIPresentationController?) -> CGRect {
        presentation.flatMap {
            $0.containerView?.convert($0.frameOfPresentedViewInContainerView, to: nil)
        } ?? .zero
    }

    private static func screen(_ controller: UIViewController) -> Screen {
        let frame = frame(of: controller.presentationController)
        return Screen(id: ObjectIdentifier(controller), frame: frame, bar: bar(of: controller, in: frame))
    }

    /// Measured from the cover's own frame, where it comes to rest, not where it is as it slides in.
    private static func bar(of cover: UIViewController, in frame: CGRect) -> Bar? {
        guard let navigation = navigationController(in: cover), let view = cover.viewIfLoaded else { return nil }
        let bar = navigation.navigationBar
        return self.bar(of: navigation, at: bar.convert(bar.bounds, to: view).offsetBy(dx: frame.minX, dy: frame.minY))
    }

    /// The front tab's navigation, while it shows a screen pushed on the tab's own.
    static var pushedNavigation: UINavigationController? {
        tabNavigation.flatMap { $0.viewControllers.count > 1 ? $0 : nil }
    }

    private static var tabs: UITabBarController? {
        PaeoniaAppWindow.rootViewController.flatMap(tabBarController)
    }

    private static var tabNavigation: UINavigationController? {
        tabs?.selectedViewController.flatMap(navigationController)
    }

    /// Where the front screen's bar shows its title, in the window. On an iPad the tabs stand there.
    var title: CGRect? {
        guard let bar = (front.map(Self.navigationController) ?? Self.tabNavigation)?.navigationBar else { return nil }
        if front == nil, let tabs = Self.tabTitles(beside: bar) { return tabs }
        let view = bar.topItem?.titleView ?? bar.topItem?.title.flatMap { title in
            Self.labels(in: bar).first { $0.text == title }
        }
        return view.map { $0.convert($0.bounds, to: nil) }
    }

    private static func tabTitles(beside bar: UINavigationBar) -> CGRect? {
        guard let tabs, let screen = tabs.selectedViewController?.viewIfLoaded else { return nil }
        let titles = Set(tabs.tabs.map(\.title))
        let row = bar.convert(bar.bounds, to: nil)
        let frames = labels(in: tabs.view, outside: screen).filter { titles.contains($0.text ?? "") }
            .map { $0.convert($0.bounds, to: nil) }.filter { $0.midY > row.minY && $0.midY < row.maxY }
        guard let first = frames.first else { return nil }
        return frames.reduce(first) { $0.union($1) }.insetBy(dx: -PaeoniaSpacing.space20, dy: 0)
    }

    private static func labels(in view: UIView, outside screen: UIView? = nil) -> [UILabel] {
        guard view !== screen, !view.isHidden, view.alpha > 0 else { return [] }
        return (view as? UILabel).map { [$0] } ?? view.subviews.flatMap { labels(in: $0, outside: screen) }
    }

    static func bar(of navigation: UINavigationController) -> Bar? {
        bar(of: navigation, at: navigation.navigationBar.convert(navigation.navigationBar.bounds, to: nil))
    }

    private static func bar(of navigation: UINavigationController, at bounds: CGRect) -> Bar? {
        guard let item = navigation.topViewController?.navigationItem else { return nil }
        let margins = buttonMargins(in: navigation.navigationBar)
        let row = CGRect(
            x: bounds.minX + margins.left, y: bounds.minY,
            width: max(0, bounds.width - margins.left - margins.right), height: PaeoniaSpacing.compactButtonHeight)
        return Bar(row: row, openEdges: openEdges(of: item, in: navigation))
    }

    /// An iPad's bar keeps its buttons closer to the edge than its `layoutMargins` say, in a sheet
    /// too, and has nothing that tells how close.
    private static func buttonMargins(in bar: UINavigationBar) -> UIEdgeInsets {
        guard bar.traitCollection.userInterfaceIdiom == .pad else { return bar.layoutMargins }
        return UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
    }

    private static func openEdges(of item: UINavigationItem, in navigation: UINavigationController)
        -> HorizontalEdge.Set {
        let bar = navigation.navigationBar
        let sideRoom = bar.layoutMargins.right + PaeoniaSpacing.compactButtonHeight + PaeoniaSpacing.space8
        // The title sits in the middle and may reach the corners.
        guard titleWidth(of: item, in: bar) / 2 <= bar.bounds.width / 2 - sideRoom else { return [] }
        var edges: HorizontalEdge.Set = []
        if navigation.viewControllers.count == 1, item.leadingItemGroups.isEmpty,
           item.leftBarButtonItems?.isEmpty != false { edges.insert(.leading) }
        if item.trailingItemGroups.isEmpty, item.rightBarButtonItems?.isEmpty != false { edges.insert(.trailing) }
        return edges
    }

    private static func titleWidth(of item: UINavigationItem, in bar: UINavigationBar) -> CGFloat {
        if let titleView = item.titleView { return titleView.bounds.width }
        guard let title = item.title, !bar.prefersLargeTitles || item.largeTitleDisplayMode == .never else { return 0 }
        let font = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: bar.traitCollection)
        return (title as NSString).size(withAttributes: [.font: font]).width
    }

    private static func tabBarController(in controller: UIViewController) -> UITabBarController? {
        if let tabs = controller as? UITabBarController { return tabs }
        return controller.children.lazy.compactMap { tabBarController(in: $0) }.first
    }

    private static func navigationController(in controller: UIViewController) -> UINavigationController? {
        if let navigation = controller as? UINavigationController {
            return navigation.isNavigationBarHidden ? nil : navigation
        }
        return controller.children.lazy.compactMap { navigationController(in: $0) }.first
    }
}
