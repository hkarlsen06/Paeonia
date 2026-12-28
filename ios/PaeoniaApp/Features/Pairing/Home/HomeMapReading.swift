import SwiftUI

/// A change above the reader belongs in the scroll offset. Applying the
/// difference in page heights also accounts for the space the map can absorb.
struct HomeMapReading: ViewModifier {
    let gameLeft: Bool
    let barHeight: CGFloat
    let mapIsVisible: Bool
    @State private var position = ScrollPosition()
    @Environment(YouPage.self) private var youPage: YouPage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private nonisolated struct Page: Equatable {
        let size: CGSize
        let offset: CGFloat
        let gameLeft: Bool
        let barHeight: CGFloat
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            // Up to the You button, which gets its outline.
            .onChange(of: youPage?.decorationRequest) {
                withAnimation(reduceMotion ? nil : PaeoniaMotion.homeLayoutChange) { position.scrollTo(edge: .top) }
            }
            .onScrollGeometryChange(for: Page.self) { geometry in
                Page(
                    size: geometry.contentSize,
                    offset: geometry.contentOffset.y + geometry.contentInsets.top,
                    gameLeft: gameLeft, barHeight: barHeight
                )
            } action: { old, new in
                guard old.offset > 1, old.size.width == new.size.width else { return }
                let change = new.size.height - old.size.height
                let gameClosed = new.gameLeft && !old.gameLeft && change < 0
                let distanceChanged = !mapIsVisible && new.barHeight != old.barHeight
                    && abs(change - (new.barHeight - old.barHeight)) < 1
                if gameClosed || distanceChanged {
                    position.scrollTo(y: max(0, old.offset + change))
                }
            }
    }
}
