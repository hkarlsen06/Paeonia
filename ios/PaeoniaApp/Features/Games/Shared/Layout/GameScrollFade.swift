import SwiftUI

extension View {
    /// Fades a scrolling game page into the solid bar over it, and with `overBar` into the buttons
    /// pinned under it. Each side fades only while something is hidden there, so a page that fits
    /// looks the same as without it.
    func gameScrollFade(
        _ color: Color = .paeoniaBackgroundSecondary, underTopBar: Bool = true, overBar: Bool = false
    ) -> some View {
        modifier(GameScrollFade(color: color, underTopBar: underTopBar, overBar: overBar))
    }
}

private struct GameScrollFade: ViewModifier {
    let color: Color
    let underTopBar: Bool
    let overBar: Bool

    /// How far each fade has come in, from 0 to 1.
    private struct Hidden: Equatable {
        var top: CGFloat = 0
        var bottom: CGFloat = 0
    }

    private static let height = PaeoniaSpacing.space32
    /// The empty space a page has at each end, which needs no fade.
    private static let margin = PaeoniaSpacing.space16
    @State private var hidden = Hidden()

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Hidden.self) { page in
                let end = page.contentSize.height + page.contentInsets.bottom
                return Hidden(
                    top: Self.strength(page.contentOffset.y + page.contentInsets.top),
                    bottom: Self.strength(end - page.visibleRect.maxY))
            } action: { _, new in hidden = new }
            .overlay(alignment: .top) {
                if underTopBar { fade(from: .top, opacity: hidden.top) }
            }
            .overlay(alignment: .bottom) {
                if overBar { fade(from: .bottom, opacity: hidden.bottom) }
            }
    }

    private static func strength(_ distance: CGFloat) -> CGFloat {
        min(1, max(0, (distance.rounded() - margin) / margin))
    }

    private func fade(from edge: UnitPoint, opacity: CGFloat) -> some View {
        LinearGradient(
            stops: [
                .init(color: color, location: 0),
                .init(color: color.opacity(0.85), location: 0.35),
                .init(color: color.opacity(0), location: 1),
            ],
            startPoint: edge, endPoint: edge == .top ? .bottom : .top
        )
        .frame(height: Self.height)
        .opacity(opacity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
