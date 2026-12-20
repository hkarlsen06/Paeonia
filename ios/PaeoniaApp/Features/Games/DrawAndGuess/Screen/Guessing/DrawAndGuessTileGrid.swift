import SwiftUI

/// The letter tiles, six to a row. A tile that sits in a slot leaves an empty cell,
/// so the grid never reflows.
struct DrawAndGuessTileGrid: View {
    let viewModel: DrawAndGuessViewModel
    let namespace: Namespace.ID

    @ScaledMetric(relativeTo: .title2) private var tileCap: CGFloat = 56
    @ScaledMetric(relativeTo: .title2) private var compactHeight = PaeoniaSpacing.compactButtonHeight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let used = viewModel.slots.placedTileIDs
        let layout = DrawAndGuessLetterLayout.tiles(
            cap: tileCap, compactHeight: compactHeight, accessibility: dynamicTypeSize.isAccessibilitySize
        )
        layout {
            ForEach(viewModel.tiles) { tile in
                cell(tile, isUsed: used.contains(tile.id))
            }
        }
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
                        .modifier(DrawAndGuessTileFlight(id: tile.id, namespace: namespace))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.paeoniaPressableIcon)
                .disabled(!acceptsTile)
                .accessibilityLabel(Text(.gamesDrawAndGuessTileLabel(String(tile.letter))))
            }
        }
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
