import SwiftUI

/// Supply both measurement and placement from the proposed width. The grid and the
/// slots sit beside the canvas in a wide window and below it on the phone. Neither
/// should size the canvas from a guessed width and correct it after the first frame.
enum DrawAndGuessLetterLayout: Layout {
    case tiles(cap: CGFloat, compactHeight: CGFloat, accessibility: Bool)
    case answer(words: [Int], height: CGFloat, accessibility: Bool)

    private struct Rows {
        let cell: CGSize
        let gap: CGFloat
        /// The left edges of the letters in each line, before centering the line.
        let offsets: [[CGFloat]]

        var height: CGFloat {
            CGFloat(offsets.count) * cell.height + CGFloat(max(0, offsets.count - 1)) * gap
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? PaeoniaSpacing.readableContentWidth
        let rows = rows(width: width, count: subviews.count)
        return CGSize(width: width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = rows(width: bounds.width, count: subviews.count)
        var index = 0
        var y = bounds.minY
        for offsets in rows.offsets {
            let x = bounds.midX - ((offsets.last ?? 0) + rows.cell.width) / 2
            for offset in offsets {
                guard index < subviews.count else { return }
                subviews[index].place(at: CGPoint(x: x + offset, y: y), proposal: ProposedViewSize(rows.cell))
                index += 1
            }
            y += rows.cell.height + rows.gap
        }
    }

    private func rows(width: CGFloat, count: Int) -> Rows {
        switch self {
        case let .tiles(cap, compactHeight, accessibility):
            let gap = PaeoniaSpacing.space8
            let target = PaeoniaSpacing.compactButtonHeight
            let columns = accessibility
                ? min(DrawAndGuessTiles.rowSize, max(1, Int((width + gap) / (cap + gap))))
                : DrawAndGuessTiles.rowSize
            // Give up spacing before shrinking a tap target in a narrow window.
            let space = width - CGFloat(columns) * target
            let columnGap = max(0, min(gap, (space / CGFloat(max(1, columns - 1))).rounded(.down)))
            let limit = max(target, accessibility ? cap : min(cap, 64))
            let tile = max(0, min(limit, ((width + columnGap) / CGFloat(columns)).rounded(.down) - columnGap))
            let compact = !accessibility && count > DrawAndGuessTiles.maxShortWordTiles
            let height = max(target, compact ? min(tile, compactHeight) : tile)
            let offsets = stride(from: 0, to: count, by: columns).map { start in
                (0..<min(columns, count - start)).map { CGFloat($0) * (tile + columnGap) }
            }
            return Rows(
                cell: CGSize(width: tile, height: height), gap: compact ? PaeoniaSpacing.space4 : gap, offsets: offsets
            )
        case let .answer(words, height, accessibility):
            return answerRows(words, width: width, height: height, accessibility: accessibility)
        }
    }

    private func answerRows(_ words: [Int], width: CGFloat, height: CGFloat, accessibility: Bool) -> Rows {
        let scale = height / DrawAndGuessTileSize.regular.height * (accessibility ? 44.0 / 28.0 : 1)
        let rowGap = accessibility ? PaeoniaSpacing.space12 : PaeoniaSpacing.space8
        let gap = PaeoniaSpacing.space4
        let spacing = PaeoniaSpacing.space16
        let layout = DrawAndGuessSlotSizing.layout(
            wordLengths: words, availableWidth: width / scale, gap: gap / scale, wordSpacing: spacing / scale
        )
        let slot = min(width, layout.slotWidth * scale)
        var offsets: [[CGFloat]] = []
        var x: CGFloat = 0
        for letters in layout.pieces {
            let length = CGFloat(letters) * (slot + gap) - gap
            if offsets.isEmpty || x + length > width {
                offsets.append([])
                x = 0
            }
            for index in 0..<letters {
                offsets[offsets.count - 1].append(x + CGFloat(index) * (slot + gap))
            }
            x += length + spacing
        }
        return Rows(cell: CGSize(width: slot, height: height), gap: rowGap, offsets: offsets)
    }
}
