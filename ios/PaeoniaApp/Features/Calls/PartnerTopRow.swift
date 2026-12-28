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
}

extension PartnerOverlayScene {
    /// What stands beside the partner's face now, which is at `face` in the window.
    func topRow(at face: CGPoint) -> PartnerTopRow {
        var row = PartnerOverlayCovers(opening: nil, closing: closing).topRow(at: face)
        // Under a chat that slid in over Us, Us's own row doesn't count.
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
    /// The navigation bar at `face` and what it shows, when there is one.
    fileprivate func topRow(at face: CGPoint) -> PartnerTopRow {
        let bars = (front ?? PaeoniaAppWindow.rootViewController).map(Self.bars) ?? []
        guard let bar = bars.last(where: { $0.convert($0.bounds, to: nil).contains(face) }) else {
            return PartnerTopRow()
        }
        let title = (bar.topItem?.titleView ?? bar.topItem?.title.flatMap { title in
            Self.labels(in: bar).first { $0.text == title }
        }).map { $0.convert($0.bounds, to: nil) }
        let parts = bar.subviews.flatMap { Self.parts(in: $0, narrowerThan: bar.bounds.width * 0.9) }
        return PartnerTopRow(
            title: title, buttons: parts.filter { $0.minY < face.y && $0.maxY > face.y },
            tabs: front == nil ? Self.tabTitles(beside: bar) : nil,
            bar: bar)
    }

    /// The bars that show in `controller`, the one on top last.
    private static func bars(in controller: UIViewController) -> [UINavigationBar] {
        let inside = ((controller as? UITabBarController)?.selectedViewController.map { [$0] } ?? controller.children)
            .flatMap(bars)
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
}
