import BorderBeamKit
import SwiftUI

/// What VoiceOver needs from the screen to describe one small board and pick
/// its cells.
struct UltimateTicTacToeSmallBoardAccess {
    let me: BoardPlayer
    let partnerName: String
    /// True when the next move may use this board and I may play.
    let isUsable: Bool
    /// The empty cells I can play here, as 0 to 8.
    let playableCells: Set<Int>
    var selectedCell: Int?
    /// Picks a cell, 0 to 8. "Lock in" plays it.
    let pick: (Int) -> Void
}

/// One of the nine boards: the surface, the grid, the marks with a tint behind
/// my partner's last one, and once the board is closed, the strike line. The
/// winner's big mark is `UltimateTicTacToeWinnerMarkView`, which the board view
/// draws above the line through the winning boards. Taps are handled by the whole board view,
/// so the cells here only carry VoiceOver.
struct UltimateTicTacToeSmallBoardView: View {
    let index: Int
    /// The side of this small board.
    let side: CGFloat
    let content: UltimateTicTacToeSmallBoardContent
    /// The cells of my partner's latest turn here, as 0 to 8.
    let lastTurnCells: Set<Int>
    let emphasis: UltimateTicTacToeEmphasis
    /// The color for `emphasis.glow`. Unused when there is no glow.
    let glowColor: Color
    /// True when it is my turn and this is the one board my move goes to.
    let showsBeam: Bool
    /// The camera's zoom. The glow shrinks by it, so a zoomed board glows as wide
    /// on screen as an unzoomed one and stays inside the board view's clip.
    let zoomScale: CGFloat
    let styles: BoardPieceStyles
    let pulseCount: Int
    let access: UltimateTicTacToeSmallBoardAccess

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let closedOpacity = 0.3
    private static let lastTurnShade = PaeoniaShade.soft
    static let positions: [LocalizedStringResource] = [
        .ultimateTicTacToePositionTopLeft, .ultimateTicTacToePositionTop, .ultimateTicTacToePositionTopRight,
        .ultimateTicTacToePositionLeft, .ultimateTicTacToePositionCenter, .ultimateTicTacToePositionRight,
        .ultimateTicTacToePositionBottomLeft, .ultimateTicTacToePositionBottom,
        .ultimateTicTacToePositionBottomRight
    ]

    private var layout: UltimateTicTacToeSmallBoardGeometry {
        UltimateTicTacToeSmallBoardGeometry(side: side)
    }

    var body: some View {
        ZStack {
            surface
            beam
            ZStack {
                gridLines
                marks
            }
            .opacity(content.state == .open ? 1 : Self.closedOpacity)
            strike
            accessibilityCells
        }
        .frame(width: side, height: side)
        .opacity(content.state == .full ? Self.closedOpacity : 1)
        .opacity(emphasis.opacity)
        .modifier(UltimateTicTacToePulse(trigger: pulseCount, isEnabled: !reduceMotion))
        .animation(reduceMotion ? PaeoniaMotion.buttonPress : UltimateTicTacToeMotion.markDraw, value: content.cells)
        .animation(reduceMotion ? PaeoniaMotion.buttonPress : UltimateTicTacToeMotion.close, value: content.state)
        .animation(PaeoniaMotion.stateChange, value: emphasis)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            Self.boardLabel(index, state: content.state, me: access.me, partnerName: access.partnerName)
        )
        .accessibilityHint(access.isUsable ? Text(.ultimateTicTacToeBoardHintA11Y) : Text(verbatim: ""))
        .accessibilityIdentifier("ultimateTicTacToe.board.\(index)")
    }

    // MARK: Drawing

    private var isGlowing: Bool {
        emphasis.glow != .none
    }

    private var isBeamActive: Bool {
        showsBeam && !reduceMotion
    }

    /// Under the beam the outline is fainter, or it would hide the beam.
    private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
        let strokeColor: Color = isBeamActive
            ? glowColor.paeoniaShade(.strong)
            : isGlowing ? glowColor.paeoniaShade(.dense) : .clear
        return shape
            .fill(.paeoniaSurfaceSecondary)
            .overlay { shape.fill(isGlowing ? glowColor.paeoniaShade(.subtle) : .clear) }
            .overlay {
                shape.strokeBorder(strokeColor, lineWidth: max(1.5, side * 0.02))
            }
            .shadow(color: isGlowing ? glowColor.paeoniaShade(.medium) : .clear, radius: side * 0.06 / zoomScale)
    }

    /// The kit's rotate family caps `strength` at 1 and ignores `tuning`, so
    /// one beam is too faint over the outline and three are added together.
    /// It ignores Reduce Motion too. Its ring and blobs are sized in points, so
    /// it draws at its size on screen and is scaled back into the zoomed board.
    private var beam: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { _ in
                BorderBeam(
                    size: .md,
                    colorVariant: .mono,
                    theme: .dark,
                    duration: 2.8,
                    active: isBeamActive,
                    borderRadius: Double(PaeoniaRadius.radius12 * zoomScale),
                    brightness: 3
                ) {
                    Color.clear.frame(width: side * zoomScale, height: side * zoomScale)
                }
            }
        }
        .colorMultiply(styles[access.me].color.mix(with: .white, by: 0.6))
        .blendMode(.plusLighter)
        .scaleEffect(1 / zoomScale)
        .frame(width: side, height: side)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var gridLines: some View {
        let layout = self.layout
        return Path { path in
            for step in 1...2 {
                let offset = layout.inset + CGFloat(step) * layout.cellSide
                path.move(to: CGPoint(x: offset, y: layout.inset))
                path.addLine(to: CGPoint(x: offset, y: side - layout.inset))
                path.move(to: CGPoint(x: layout.inset, y: offset))
                path.addLine(to: CGPoint(x: side - layout.inset, y: offset))
            }
        }
        // 0.4 keeps the lines at about 3:1 on the board, so the cells read clearly.
        .stroke(
            Color.paeoniaTextPrimary.paeoniaShade(.medium),
            style: StrokeStyle(lineWidth: max(1, side * 0.014), lineCap: .round)
        )
    }

    /// Each mark sits in an overlay on a cell-sized frame, so its transition
    /// scales and opens around the mark and not around the whole small board.
    /// My partner's last mark has a soft tint behind it once it has drawn in.
    private var marks: some View {
        ForEach(0..<9, id: \.self) { cell in
            Color.clear
                .frame(width: layout.cellSide, height: layout.cellSide)
                .background { lastTurnTint(cell) }
                .overlay {
                    if let player = content.cells[cell] {
                        BoardMarkView(style: styles[player], tint: styles[player].color)
                            .frame(width: layout.cellSide * 0.62, height: layout.cellSide * 0.62)
                            .transition(markTransition)
                    }
                }
                .position(layout.cellCenter(cell))
        }
    }

    /// Its own animation, so the fade never changes how a new mark draws in.
    private func lastTurnTint(_ cell: Int) -> some View {
        let isLastTurn = lastTurnCells.contains(cell)
        return ZStack {
            if isLastTurn, let player = content.cells[cell] {
                RoundedRectangle(cornerRadius: layout.cellSide * 0.18, style: .continuous)
                    .fill(styles[player].color.paeoniaShade(Self.lastTurnShade))
                    .padding(layout.cellSide * 0.08)
                    .boardLastTurnHalo(afterLanding: UltimateTicTacToeTiming.markDraw)
            }
        }
        .animation(BoardLastTurnHalo.fadeOut(reduceMotion: reduceMotion), value: isLastTurn)
    }

    private var markTransition: AnyTransition {
        reduceMotion ? .opacity : AnyTransition(UltimateTicTacToeInkReveal())
    }

    private var winner: BoardPlayer? {
        if case .won(let player) = content.state { player } else { nil }
    }

    /// The line always exists and only its progress changes, so it trims in
    /// when the board closes instead of appearing whole. It lies under the big
    /// mark in a paler color, so the mark stays clear.
    private var strike: some View {
        let ends = layout.strikeLine(through: content.winningCells)
        let color = winner.map { styles[$0].color } ?? Color.paeoniaAccentPrimary
        return UltimateTicTacToeStrikeShape(
            start: ends?.start ?? .zero,
            end: ends?.end ?? .zero,
            progress: reduceMotion || winner != nil ? 1 : 0
        )
        .stroke(color, style: StrokeStyle(lineWidth: layout.cellSide * 0.14, lineCap: .round))
        .shadow(color: color.paeoniaShade(.medium), radius: layout.cellSide * 0.12)
        .saturation(UltimateTicTacToeWinnerMarkView.lineSaturation)
        .opacity(winner == nil ? 0 : UltimateTicTacToeWinnerMarkView.lineOpacity)
    }

    // MARK: VoiceOver

    private var accessibilityCells: some View {
        ForEach(0..<9, id: \.self) { cell in
            let center = layout.hitRect(cell)
            Color.clear
                .frame(width: center.width, height: center.height)
                .position(x: center.midX, y: center.midY)
                .accessibilityElement()
                .accessibilityLabel(Self.cellLabel(
                    index * 9 + cell, owner: content.cells[cell], isLastTurn: lastTurnCells.contains(cell),
                    me: access.me, partnerName: access.partnerName
                ))
                .accessibilityAddTraits(access.selectedCell == cell ? .isSelected : [])
                .accessibilityAddTraits(access.playableCells.contains(cell) ? .isButton : [])
                .accessibilityAction {
                    if access.playableCells.contains(cell) {
                        access.pick(cell)
                    }
                }
                .accessibilityIdentifier("ultimateTicTacToe.cell.\(index * 9 + cell)")
                .allowsHitTesting(false)
        }
    }

    static func boardLabel(
        _ index: Int, state: UltimateTicTacToeBoard.SmallBoard, me: BoardPlayer, partnerName: String
    ) -> Text {
        let number = index + 1
        switch state {
        case .open:
            return Text(.ultimateTicTacToeBoardOpenA11Y(number, String(localized: positions[index])))
        case .won(let player):
            if player == me {
                return Text(.ultimateTicTacToeBoardWonByYouA11Y(number))
            }
            return Text(.ultimateTicTacToeBoardWonByPartnerA11Y(number, partnerName))
        case .full:
            return Text(.ultimateTicTacToeBoardFullA11Y(number))
        }
    }

    static func cellLabel(
        _ move: Int, owner: BoardPlayer?, isLastTurn: Bool, me: BoardPlayer, partnerName: String
    ) -> Text {
        let state = if owner == nil {
            String(localized: .gamesCellEmpty)
        } else if owner == me {
            String(localized: .gamesCellYours)
        } else if isLastTurn {
            String(localized: .boardGamesLastTurnA11Y(partnerName))
        } else {
            partnerName
        }
        return Text(.ultimateTicTacToeBoardCell(move / 9 + 1, move % 9 / 3 + 1, move % 3 + 1, state))
    }
}

/// The winner's big mark over a closed small board. The board view draws all
/// nine above the line through the winning boards, so no line crosses a mark.
struct UltimateTicTacToeWinnerMarkView: View {
    /// Strike lines are paler than the marks they sit under.
    static let lineSaturation = 0.45
    static let lineOpacity = 0.7

    let side: CGFloat
    let content: UltimateTicTacToeSmallBoardContent
    let emphasis: UltimateTicTacToeEmphasis
    let styles: BoardPieceStyles
    let pulseCount: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if case .won(let winner) = content.state {
                BoardMarkView(style: styles[winner], tint: styles[winner].color)
                    .frame(width: side * 0.7, height: side * 0.7)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .frame(width: side, height: side)
        .opacity(emphasis.opacity)
        .modifier(UltimateTicTacToePulse(trigger: pulseCount, isEnabled: !reduceMotion))
        .animation(reduceMotion ? PaeoniaMotion.buttonPress : UltimateTicTacToeMotion.close, value: content.state)
        .animation(PaeoniaMotion.stateChange, value: emphasis)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
