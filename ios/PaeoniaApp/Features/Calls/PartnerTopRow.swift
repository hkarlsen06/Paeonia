import UIKit

/// What a screen has in its top row, in the window. A notice beside the partner's face finds its room there.
nonisolated struct PartnerTopRow: Equatable {
    /// The screen's title, or what it has in the middle instead.
    var title: CGRect?
    /// Each button, or the buttons that share one piece of glass.
    var buttons: [CGRect] = []
    /// An iPad's tabs stand in the middle of the row.
    var tabs: CGRect?
    /// The bar that draws the row, unless the screen draws its own.
    var bar: UINavigationBar?
    /// Where that bar is, or comes to rest.
    var barFrame = CGRect.zero
}

extension PartnerOverlayScene {
    /// What stands beside the partner's face now, which is at `face` in the window.
    func topRow(at face: CGPoint) -> PartnerTopRow {
        let hasChat = cover == nil && slide.progress == 1
        var row = PartnerOverlayCovers(opening: nil, closing: closing).topRow(at: face, inChat: hasChat)
        // Under a chat that slid in, the tab's own row doesn't count.
        guard row.bar != nil || !hasChat else { return row }
        for view in markers.allObjects where row.bar.map(view.isDescendant(of:)) ?? true {
            guard let mark = marks[ObjectIdentifier(view)], mark.owner == cover?.id,
                  mark.frame.minY < face.y, mark.frame.maxY > face.y else { continue }
            if mark.region == .barButtons { row.buttons.append(mark.frame) }
            if mark.region == .title { row.title = mark.frame }
        }
        if let title = row.title { row.buttons.removeAll { $0.intersects(title) } }
        return row
    }
}

extension PartnerOverlayCovers {
    /// What the navigation bar at `face` shows, when there is one. A screen that draws its own row leaves the bar
    /// empty behind it. `inChat` is for the chat that slides in over the tabs.
    fileprivate func topRow(at face: CGPoint, inChat: Bool) -> PartnerTopRow {
        let screen = front ?? (inChat ? nil : Self.tabs) ?? PaeoniaAppWindow.rootViewController
        let bars = screen.map { Self.bars(in: $0, outside: inChat ? Self.tabs : nil) } ?? []
        // The chat may still be on its way in from the side.
        var row = bars.map { Self.row(of: $0, at: face, restsAtEdge: inChat) }
            .last { $0.title != nil || !$0.buttons.isEmpty } ?? PartnerTopRow()
        if front == nil, !inChat { row.tabs = tabTitles(at: face.y) }
        return row
    }

    private static func row(of bar: UINavigationBar, at face: CGPoint, restsAtEdge: Bool) -> PartnerTopRow {
        let now = bar.convert(bar.bounds, to: nil)
        let frame = restsAtEdge ? now.offsetBy(dx: -now.minX, dy: 0) : now
        guard frame.contains(face) else { return PartnerTopRow() }
        let title = bar.topItem?.titleView ?? bar.topItem?.title.flatMap { title in
            labels(in: bar).first { $0.text == title }
        }
        func place(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: frame.minX - now.minX, dy: 0) }
        let parts = bar.subviews.flatMap { parts(in: $0, narrowerThan: bar.bounds.width * 0.9) }.map(place)
        return PartnerTopRow(
            title: title.map { place($0.convert($0.bounds, to: nil)) },
            buttons: parts.filter { $0.minY < face.y && $0.maxY > face.y }, bar: bar, barFrame: frame)
    }

    /// The bars that show in `controller`, the one on top last.
    private static func bars(in controller: UIViewController, outside other: UIViewController?) -> [UINavigationBar] {
        guard controller !== other else { return [] }
        let children = (controller as? UITabBarController)?.selectedViewController.map { [$0] } ?? controller.children
        let inside = children.flatMap { bars(in: $0, outside: other) }
        guard let navigation = controller as? UINavigationController, !navigation.isNavigationBarHidden,
              navigation.navigationBar.window != nil else { return inside }
        return [navigation.navigationBar] + inside
    }

    /// UIKit has no public way to ask where a bar's buttons are. Its own containers are as wide as the bar, or
    /// have no size at all.
    private static func parts(in view: UIView, narrowerThan width: CGFloat) -> [CGRect] {
        guard !view.isHidden, view.alpha > 0 else { return [] }
        guard view.bounds.width < 1 || view.bounds.width >= width else { return [view.convert(view.bounds, to: nil)] }
        return view.subviews.flatMap { parts(in: $0, narrowerThan: width) }
    }

    private func tabTitles(at y: CGFloat) -> CGRect? {
        guard let tabs = Self.tabs, let screen = tabs.selectedViewController?.viewIfLoaded else { return nil }
        let titles = Set(tabs.tabs.map(\.title))
        let frames = Self.labels(in: tabs.view, outside: screen).filter { titles.contains($0.text ?? "") }
            .map { $0.convert($0.bounds, to: nil) }.filter { abs($0.midY - y) < PaeoniaSpacing.compactButtonHeight / 2 }
        guard let first = frames.first else { return nil }
        return frames.reduce(first) { $0.union($1) }.insetBy(dx: -PaeoniaSpacing.space20, dy: 0)
    }

    private static func labels(in view: UIView, outside screen: UIView? = nil) -> [UILabel] {
        guard view !== screen, !view.isHidden, view.alpha > 0 else { return [] }
        return (view as? UILabel).map { [$0] } ?? view.subviews.flatMap { labels(in: $0, outside: screen) }
    }
}
