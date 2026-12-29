import SwiftUI
import UIKit

extension EnvironmentValues {
    /// How far the card at the top of the app's screens has moved them down, also on the way.
    @Entry var pageCardHeight: CGFloat = 0
}

extension View {
    /// Shows a card at the top of the app's screens and moves them down by its height.
    func pageCard(_ card: some View) -> some View {
        modifier(PageCard(card: card))
    }
}

/// The screens keep their size and get more room at the top, which the navigation bars follow. A bar in
/// screens that were made smaller stood in the wrong place for as long as they moved.
private struct PageCard<Card: View>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var height: CGFloat = 0
    let card: Card

    func body(content: Content) -> some View {
        content
            .modifier(GrowingPageRoom(height: height))
            .overlay(alignment: .top) {
                card
                    // First in line for VoiceOver, before the page it stands over.
                    .accessibilityElement(children: .contain)
                    .accessibilitySortPriority(1)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { new in
                        let room = new > 0 ? new + PaeoniaSpacing.space8 : 0
                        withAnimation(reduceMotion ? nil : PaeoniaMotion.pageCard) { height = room }
                    }
            }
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

private struct PageCardRoom: UIViewRepresentable {
    let height: CGFloat

    func makeUIView(context _: Context) -> PageCardRoomView {
        let view = PageCardRoomView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: PageCardRoomView, context _: Context) {
        view.height = height
        view.makeRoom()
    }
}

private final class PageCardRoomView: UIView {
    var height: CGFloat = 0

    /// The tabs can come after the card.
    override func layoutSubviews() {
        super.layoutSubviews()
        makeRoom()
    }

    func makeRoom() {
        guard let root = window?.rootViewController, let tabs = Self.tabs(in: root),
              tabs.additionalSafeAreaInsets.top != height else { return }
        tabs.additionalSafeAreaInsets.top = height
    }

    private static func tabs(in controller: UIViewController) -> UITabBarController? {
        controller as? UITabBarController ?? controller.children.lazy.compactMap(tabs).first
    }
}
