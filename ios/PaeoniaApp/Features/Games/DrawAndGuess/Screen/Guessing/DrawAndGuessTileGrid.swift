import SwiftUI

/// The letter tiles, six to a row. A tile that sits in a slot leaves an empty cell,
/// so the grid never reflows.
struct DrawAndGuessTileGrid: View {
    let viewModel: DrawAndGuessViewModel
    let namespace: Namespace.ID

    @State private var availableWidth: CGFloat = 340
    @ScaledMetric(relativeTo: .title2) private var tileCap: CGFloat = 56
    @ScaledMetric(relativeTo: .title2) private var compactHeight = PaeoniaSpacing.compactButtonHeight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let gap = PaeoniaSpacing.space8
    private var columnCount: Int {
        guard dynamicTypeSize.isAccessibilitySize else { return DrawAndGuessTiles.rowSize }
        return max(1, min(DrawAndGuessTiles.rowSize, Int((availableWidth + Self.gap) / (tileCap + Self.gap))))
    }

    private var columnGap: CGFloat {
        // Give up spacing before shrinking a tap target in a very narrow window.
        let space = availableWidth - CGFloat(columnCount) * PaeoniaSpacing.compactButtonHeight
        return max(0, min(Self.gap, (space / CGFloat(max(1, columnCount - 1))).rounded(.down)))
    }

    private var tileWidth: CGFloat {
        let cap = dynamicTypeSize.isAccessibilitySize ? tileCap : min(tileCap, 64)
        let columns = CGFloat(columnCount)
        let width = ((availableWidth - columnGap * (columns - 1)) / columns).rounded(.down)
        return max(0, min(max(PaeoniaSpacing.compactButtonHeight, cap), width))
    }

    /// Four rows otherwise use more space than the drawing. Keep the full column width
    /// and a 44 pt target, and let accessibility sizes use their naturally larger grid.
    private var usesCompactRows: Bool {
        !dynamicTypeSize.isAccessibilitySize && viewModel.tiles.count > DrawAndGuessTiles.maxShortWordTiles
    }

    private var tileHeight: CGFloat {
        let height = usesCompactRows ? min(compactHeight, tileWidth) : tileWidth
        return max(PaeoniaSpacing.compactButtonHeight, height)
    }

    private var rows: [[DrawAndGuessTile]] {
        stride(from: 0, to: viewModel.tiles.count, by: columnCount).map {
            Array(viewModel.tiles[$0..<min($0 + columnCount, viewModel.tiles.count)])
        }
    }

    var body: some View {
        let used = viewModel.slots.placedTileIDs
        VStack(spacing: usesCompactRows ? PaeoniaSpacing.space4 : Self.gap) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: columnGap) {
                    ForEach(row) { tile in
                        cell(tile, isUsed: used.contains(tile.id))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        .animation(DrawAndGuessTileFlight.animation(reduceMotion: reduceMotion), value: used)
        .accessibilityIdentifier("draw.guess.tiles")
    }

    private func cell(_ tile: DrawAndGuessTile, isUsed: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
                .fill(.paeoniaSurfaceSecondary)
            if !isUsed {
                Button {
                    place(tile)
                } label: {
                    DrawAndGuessTileFace(letter: tile.letter)
                        .frame(width: tileWidth, height: tileHeight)
                        .modifier(DrawAndGuessTileFlight(id: tile.id, namespace: namespace))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.paeoniaPressableIcon)
                .disabled(!acceptsTile)
                .accessibilityLabel(Text(.gamesDrawAndGuessTileLabel(String(tile.letter))))
            }
        }
        .frame(width: tileWidth, height: tileHeight)
    }

    private var acceptsTile: Bool {
        viewModel.phase.allowsGuessing && (viewModel.isShowingWrongGuess || !viewModel.slots.isFull)
    }

    private func place(_ tile: DrawAndGuessTile) {
        guard acceptsTile, !viewModel.slots.placedTileIDs.contains(tile.id) else { return }
        let slot = viewModel.slots.slots.first {
            !$0.isGap && !$0.isHint && (viewModel.isShowingWrongGuess || $0.tile == nil)
        }
        let total = viewModel.slots.slots.count { !$0.isGap }
        let number = slot.map { slot in viewModel.slots.slots.prefix(slot.id + 1).count { !$0.isGap } }
        PaeoniaHaptics.selection()
        GameSound.climb.play(variation: GameSound.climbStep((number ?? total) - 1, of: total))
        viewModel.placeTile(tile)
        if let slot, let number, viewModel.slots.slots.indices.contains(slot.id),
           viewModel.slots.slots[slot.id].tile != nil {
            AccessibilityNotification.Announcement(
                String(localized: .gamesDrawAndGuessGuessPlaced(String(tile.letter), number))
            ).post()
        }
    }
}
