import SwiftUI
import UIKit

extension EnvironmentValues {
    /// How far the card at the top of the app's screens has moved them down, also on the way.
    @Entry var pageCardHeight: CGFloat = 0
    /// The card lies over the page, which had too little height to move down.
    @Entry var pageCardCoversPage = false
}

extension View {
    /// Shows a card at the top of the app's screens and moves them down by its height.
    func pageCard(_ card: some View) -> some View {
        modifier(PageCard(card: card))
    }

    /// Moves a navigation that lies beside the tabs down for the card too. It goes on the first screen in it.
    func makesRoomForPageCard() -> some View {
        modifier(NavigationPageRoom())
    }
}

/// The screens keep their size and get more room at the top, which the navigation bars follow. A bar in
/// screens that were made smaller stood in the wrong place for as long as they moved.
private struct PageCard<Card: View>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var height: CGFloat = 0
    @State private var cardHeight: CGFloat = 0
    @State private var screenHeight: CGFloat = 0
    let card: Card

    /// The least a page keeps under the card: its top bar, the tab bar and some of what it shows. With less, the tabs
    /// on a folded iPhone Duo slide off the screen.
    private var leastPage: CGFloat { 170 }

    private var room: CGFloat { cardHeight > 0 ? cardHeight + PaeoniaSpacing.space8 : 0 }

    /// In the largest text the card can fill the screen. The pages then stay where they are, and it lies over them
    /// until it is answered. Moved down, they had no height left, and their top bar turned black under the tab bar.
    private var coversPage: Bool { room > 0 && screenHeight - room < leastPage }

    func body(content: Content) -> some View {
        content
            .modifier(GrowingPageRoom(height: height))
            .background {
                // The keyboard takes from it too, so what someone writes stays in sight between it and the card.
                Color.clear
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { new in
                        screenHeight = new
                        makeRoom()
                    }
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .top) {
                card
                    // First in line for VoiceOver, before the page it stands over.
                    .accessibilityElement(children: .contain)
                    .accessibilitySortPriority(1)
                    .environment(\.pageCardCoversPage, coversPage)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { new in
                        cardHeight = new
                        makeRoom()
                    }
            }
    }

    private func makeRoom() {
        let new = coversPage ? 0 : room
        guard new != height else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.pageCard) { height = new }
    }
}

/// Gives the room a little at a time, so everything on a page moves together. UIKit's own animation moved
/// the bars but let some of the page jump ahead, and SwiftUI doesn't animate the values of a UIKit view.
private struct GrowingPageRoom: ViewModifier, Animatable {
    var height: CGFloat

    var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.pageCardHeight, height)
            .background { PageCardRoom(height: height).accessibilityHidden(true) }
    }
}

private struct NavigationPageRoom: ViewModifier {
    @Environment(\.pageCardHeight) private var height

    func body(content: Content) -> some View {
        content.background { PageCardRoom(height: height, place: .navigation).accessibilityHidden(true) }
    }
}

private struct PageCardRoom: UIViewRepresentable {
    enum Place {
        /// Beside the tabs.
        case tabs
        /// On a screen inside a navigation that lies beside the tabs.
        case navigation
    }

    let height: CGFloat
    var place = Place.tabs

    func makeUIView(context _: Context) -> PageCardRoomView {
        let view = PageCardRoomView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: PageCardRoomView, context _: Context) {
        view.place = place
        view.height = height
        view.makeRoom()
    }
}

private final class PageCardRoomView: UIView {
    var place = PageCardRoom.Place.tabs
    var height: CGFloat = 0
    /// Kept for when this view is out of the window, such as under a cover.
    private weak var screens: UIViewController?

    /// The tabs can come after the card.
    override func layoutSubviews() {
        super.layoutSubviews()
        makeRoom()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        makeRoom()
    }

    func makeRoom() {
        if window != nil { screens = found }
        guard let screens, screens.additionalSafeAreaInsets.top != height else { return }
        screens.additionalSafeAreaInsets.top = height
    }

    private var found: UIViewController? {
        switch place {
        case .tabs: window?.rootViewController.flatMap(Self.tabs)
        case .navigation: gameNavigationController()
        }
    }

    private static func tabs(in controller: UIViewController) -> UITabBarController? {
        controller as? UITabBarController ?? controller.children.lazy.compactMap(tabs).first
    }
}
