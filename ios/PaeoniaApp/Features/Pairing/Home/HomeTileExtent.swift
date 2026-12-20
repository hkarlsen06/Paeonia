import SwiftUI

/// How far across the Us tab's tile pictures reach: from the calendar's left edge to the
/// drawing's right edge, in `HomeTileExtent.space`. On the map layout the envelope and the
/// words of today's question narrow to it, and so does the envelope row of a waiting letter.
/// In the other cards, above the tiles or under them, only the trailing chevron moves
/// in to the drawing's edge. Their round icons and avatars keep the card's padding, so they sit
/// concentric with its corners.
nonisolated struct HomeTileExtent: Equatable {
    static let space = "homeTiles"

    var minX: CGFloat
    var maxX: CGFloat

    /// How far a view with this frame in `space` must be inset on each side to fit.
    func insets(for frame: Self) -> (leading: CGFloat, trailing: CGFloat) {
        (max(0, minX - frame.minX), max(0, frame.maxX - maxX))
    }
}

enum HomeTileExtentKey: PreferenceKey {
    static let defaultValue: HomeTileExtent? = nil

    static func reduce(value: inout HomeTileExtent?, nextValue: () -> HomeTileExtent?) {
        guard let next = nextValue() else { return }
        value = value.map { HomeTileExtent(minX: min($0.minX, next.minX), maxX: max($0.maxX, next.maxX)) } ?? next
    }
}

extension EnvironmentValues {
    /// Set on the map layout's cards. Nil elsewhere, where nothing narrows to the tiles.
    @Entry var homeTileExtent: HomeTileExtent?
    /// This card has moved aside for its swipe button (`homeCardSwipesAway`).
    @Entry var homeCardIsSwiped = false
}

extension View {
    /// Reports this tile picture's edges to `HomeTileExtentKey`.
    func homeTilePicture() -> some View {
        background {
            GeometryReader { proxy in
                let frame = proxy.frame(in: .named(HomeTileExtent.space))
                Color.clear.preference(
                    key: HomeTileExtentKey.self, value: HomeTileExtent(minX: frame.minX, maxX: frame.maxX)
                )
            }
        }
    }

    /// Narrows this view's `edges` to the tile pictures' edges where `sharesHomeTileExtent`
    /// hands them down. Elsewhere it keeps its width.
    func narrowsToHomeTiles(_ edges: HorizontalEdge.Set = [.leading, .trailing]) -> some View {
        modifier(HomeTileNarrowing(edges: edges))
    }

    /// Hands the tile pictures' edges inside this view to the views around them.
    func sharesHomeTileExtent() -> some View {
        modifier(HomeTileExtentSharing())
    }
}

private struct HomeTileExtentSharing: ViewModifier {
    @State private var extent: HomeTileExtent?

    func body(content: Content) -> some View {
        content
            .environment(\.homeTileExtent, extent)
            .onPreferenceChange(HomeTileExtentKey.self) { extent = $0 }
            .coordinateSpace(.named(HomeTileExtent.space))
    }
}

private struct HomeTileNarrowing: ViewModifier {
    let edges: HorizontalEdge.Set
    @Environment(\.homeTileExtent) private var extent
    @Environment(\.homeCardIsSwiped) private var isSwiped
    /// The width this view is offered, in `HomeTileExtent.space`. The frame takes exactly
    /// that width, so content that can't narrow as far as the tiles overflows it instead of
    /// moving it. A measured frame that moved would change the insets, and those would
    /// move it again on every frame. A swiped card keeps the frame it had before the swipe,
    /// or it would narrow by however far it moved.
    @State private var frame: HomeTileExtent?

    func body(content: Content) -> some View {
        let insets = if let extent, let frame { extent.insets(for: frame) } else { (leading: 0.0, trailing: 0.0) }
        content
            .padding(.leading, edges.contains(.leading) ? insets.leading : 0)
            .padding(.trailing, edges.contains(.trailing) ? insets.trailing : 0)
            .frame(minWidth: 0, maxWidth: .infinity)
            .onGeometryChange(for: HomeTileExtent.self) { proxy in
                let frame = proxy.frame(in: .named(HomeTileExtent.space))
                return HomeTileExtent(minX: frame.minX, maxX: frame.maxX)
            } action: {
                if !isSwiped { frame = $0 }
            }
    }
}
