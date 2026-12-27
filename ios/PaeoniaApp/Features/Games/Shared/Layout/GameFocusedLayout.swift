import SwiftUI

/// A phase without the square or page: choose, waiting, status. Content that
/// scrolls at one width, and a bar of buttons pinned at the bottom.
/// `paeoniaBottomBar` lets the keyboard cover the bar instead of lifting it. A
/// bar whose button belongs to the field, like Lock in, rides above the keyboard
/// instead.
struct GameFocusedLayout<Content: View, Bottom: View>: View {
    /// The content grows to the height the bar leaves, so it can center itself
    /// with spacers. It still scrolls when it is taller.
    var fillsHeight = false
    var contentWidth = PaeoniaSpacing.focusedContentWidth
    var barRidesKeyboard = false
    /// The ID of the field being written in. iOS only keeps the text above the bar that rides the
    /// keyboard, which leaves half the field behind it when the page is short of room.
    var writingIn: AnyHashable?
    var barBackground = Color.paeoniaBackgroundSecondary
    /// False under a see-through bar, where the system blurs the page on its own.
    var fadesUnderTopBar = true
    @ViewBuilder var content: Content
    @ViewBuilder var bottom: Bottom

    @State private var barHeight: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { proxy in
            // A tall stack of result actions should never crowd the cards out of view.
            let scrollsBottom = !barRidesKeyboard && (
                dynamicTypeSize.isAccessibilitySize || GameMetrics.scrollsActions(barHeight, in: proxy.size.height)
            )
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        content
                            .padding(.vertical, PaeoniaSpacing.space16)
                            .frame(minHeight: fillsHeight ? max(0, proxy.size.height - barHeight) : 0, alignment: .top)
                            .paeoniaReadableWidth(in: proxy, maxWidth: contentWidth)
                        if scrollsBottom, Bottom.self != EmptyView.self { bar(in: proxy) }
                    }
                }
                .onChange(of: writingIn) { showField(with: reader) }
                .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, _ in
                    showField(with: reader)
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .gameScrollFade(
                barBackground, underTopBar: fadesUnderTopBar,
                overBar: !scrollsBottom && Bottom.self != EmptyView.self)
            .partnerOverlayScrollContent(columnWidth: contentWidth)
            .scrollDismissesKeyboard(.interactively)
            .modifier(BottomBar(ridesKeyboard: barRidesKeyboard) {
                if !scrollsBottom, Bottom.self != EmptyView.self {
                    bar(in: proxy)
                        .background(barBackground)
                        .paeoniaBannerBottomEdge()
                }
            })
        }
    }

    /// Scrolls no further than it takes to show the whole field.
    private func showField(with reader: ScrollViewProxy) {
        guard let writingIn else { return }
        reader.scrollTo(writingIn)
    }

    private func bar(in proxy: GeometryProxy) -> some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            bottom
        }
        .padding(.vertical, PaeoniaSpacing.space8)
        .paeoniaReadableWidth(in: proxy, maxWidth: PaeoniaSpacing.focusedContentWidth)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
    }
}

private struct BottomBar<Bar: View>: ViewModifier {
    let ridesKeyboard: Bool
    @ViewBuilder let bar: () -> Bar

    func body(content: Content) -> some View {
        if ridesKeyboard {
            content.safeAreaInset(edge: .bottom, spacing: 0) { bar() }
        } else {
            content.paeoniaBottomBar(spacing: 0) { bar() }
        }
    }
}

extension GameFocusedLayout where Bottom == EmptyView {
    init(
        fillsHeight: Bool = false,
        contentWidth: CGFloat = PaeoniaSpacing.focusedContentWidth,
        @ViewBuilder content: () -> Content
    ) {
        self.init(fillsHeight: fillsHeight, contentWidth: contentWidth, content: content, bottom: { EmptyView() })
    }
}
