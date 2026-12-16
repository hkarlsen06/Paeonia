import SwiftUI

/// A narrow board's width. Wide layouts share the drawing games' square sizing.
enum BoardGameMetrics {
    /// The board never grows past this on a phone or in a narrow window.
    static let maxBoard: CGFloat = 560
}

extension EnvironmentValues {
    /// The share of a board view's height, around its middle, that the board fits in.
    /// A board that bleeds draws past the space the layout gave it, so it fits in less than all of its view.
    @Entry var boardFitHeight: CGFloat = 1
}

/// The arrangement of a board game screen: the players, the board, the status row,
/// Ludo's color circles and the stake, with the bottom content pinned and the line
/// that says the partner is away under it.
///
/// The board gets up to `BoardGameMetrics.maxBoard` points of width, or a square
/// of the wide layout's side, and fits itself inside that space, for example
/// with `aspectRatio(_:contentMode: .fit)`.
///
/// - A phone and a narrow window show one column that never scrolls. The board
///   shrinks first when the screen is short. The rows keep to a readable width.
///   The stake sits under the column, above the bottom content, and rises with the
///   keyboard while the starter writes it. The keyboard covers the column instead of
///   squeezing the board.
/// - A board that bleeds draws over the whole screen, and every row floats over its
///   scene. The board fits in a space that only the screen decides, so its camera holds
///   still while the rows, the color circles, the stake and a result come and go.
/// - At accessibility text sizes the column scrolls, the board keeps its size and
///   the stake comes after the status row.
/// - A wide window puts the board on the left and everything else in a column on
///   the right, with the bottom content at the column's bottom. A board that
///   bleeds, like Ludo's, keeps the one column there too.
struct BoardGameScreenLayout<Board: View, Bottom: View>: View {
    let content: BoardGameShellContent
    /// The text the starter writes before the first move.
    @Binding var stakeDraft: String
    /// A board that fills the screen sideways, past the padding, and takes the
    /// height that is left. It fills any space it is given.
    var boardBleeds = false
    var boardIsReady = true
    /// A tap on one of Ludo's color circles.
    let onPickColor: (LudoColor) -> Void
    @ViewBuilder var board: Board
    /// The result panel, the offline line, or the invite under a board that bleeds.
    @ViewBuilder var bottom: Bottom

    @Environment(\.callBubbleSource) private var overlay
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The height of the right column's rows in the wide layout.
    @State private var wideRowsHeight: CGFloat = 0
    @State private var wideBottomHeight: CGFloat = 0
    /// Where a board that bleeds fits, in the column's coordinates (`BoardGameGlide.space`).
    @State private var bleedSlotFrame: CGRect = .zero

    var body: some View {
        GeometryReader { proxy in
            // A board that bleeds keeps the one column on a wide screen too, so it spans
            // the whole width instead of a box beside the rows.
            if !boardBleeds, GameMetrics.isWide(proxy.size) {
                wide(proxy)
            } else if dynamicTypeSize.isAccessibilitySize {
                scrolling
            } else if boardBleeds {
                bleeding.boardPartnerLayout()
            } else {
                fixed.boardPartnerLayout()
            }
        }
        .environment(\.boardCountInResult, countInResult)
        .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
    }

    private var countInResult: Bool {
        !dynamicTypeSize.isAccessibilitySize && content.result?.playStyle == .together
            && overlay?.shownLayer == .bubble
    }

    // MARK: Rows

    @ViewBuilder private var playersRow: some View {
        if boardBleeds {
            LudoPlayersRow(
                me: content.me, partner: content.partner, turn: content.turn,
                partnerName: content.partner.name, partnerIsHere: content.partnerStatus == .here,
                result: content.result
            )
        } else {
            GamePlayersRow(
                me: content.me, partner: content.partner, turn: content.turn,
                partnerName: content.partner.name, partnerIsHere: content.partnerStatus == .here,
                showsMarks: true,
                result: content.result
            )
        }
    }

    @ViewBuilder
    private var stakeRow: some View {
        if content.stake != .hidden {
            BoardGameStakeRow(
                state: content.stake,
                draft: $stakeDraft,
                partnerName: content.partner.name
            )
            .boardControlsReady(boardIsReady)
        }
    }

    @ViewBuilder
    private var colorRow: some View {
        if let choice = content.colorChoice {
            BoardGameColorPicker(choice: choice, onPick: onPickColor)
                .boardControlsReady(boardIsReady)
        }
    }

    private var statusRow: some View {
        BoardGameStatusRow(
            turn: content.turn,
            me: content.me,
            partner: content.partner,
            extraTurnCount: content.extraTurnCount,
            hint: content.hint,
            isOverScene: boardBleeds
        )
        .boardControlsReady(boardIsReady)
    }

    private var scoreHeader: some View {
        BoardGameScoreHeader(score: content.score, me: content.me, partner: content.partner, history: content.history)
    }

    /// The rows above the board.
    private var header: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            scoreHeader
            playersRow
        }
    }

    // MARK: Narrow

    private var fixed: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            header.partnerOverlayRegion(.boardHeader).paeoniaReadableWidth()
            // Takes the height that is left and centers the board and the status row in it.
            VStack(spacing: PaeoniaSpacing.space12) {
                boardSlot.boardGameFrame(.board).partnerOverlayRegion(.playfield)
                statusRow
                    .partnerOverlayRegion(.avoid)
                    .paeoniaReadableWidth()
                    // A result comes with the turn, and the row glides with the board.
                    .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: content.turn)
            }
            .frame(maxHeight: .infinity)
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.vertical, PaeoniaSpacing.space8)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        // Outside the bottom bar, which hides while the keyboard is up.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            stakeRow
                .contentMargins(for: .container, edges: .horizontal)
                .padding(.top, PaeoniaSpacing.space8)
                .paeoniaReadableWidth()
                // The board can be under it while the keyboard is up for the bet. A fixed
                // bet leaves it clear so a gliding board isn't cut off.
                .background(content.stake != .writable ? Color.clear : .paeoniaBackgroundSecondary)
                .animation(PaeoniaMotion.stateChange, value: content.stake)
                .paeoniaBannerBottomEdge()
                // The bet moves up with the board when the result panel comes. While the bet
                // is written it rises with the keyboard instead, and a change of the bet
                // animates itself.
                .modifier(BoardGameGlide(
                    isEnabled: !reduceMotion && content.stake != .writable,
                    scales: false,
                    key: content.stake
                ))
        }
        .paeoniaBottomBar { bottomBar }
        .coordinateSpace(.named(BoardGameGlide.space))
    }

    private var scrolling: some View {
        ScrollView {
            VStack(spacing: PaeoniaSpacing.space16) {
                header
                    .contentMargins(for: .container, edges: .horizontal)
                boardSlot
                    .aspectRatio(boardBleeds ? 1 : nil, contentMode: .fit)
                Group {
                    statusRow
                    colorRow
                    stakeRow
                    if content.result != nil { bottomStack }
                }
                .contentMargins(for: .container, edges: .horizontal)
            }
            .animation(PaeoniaMotion.stateChange, value: content.stake)
            .animation(PaeoniaMotion.stateChange, value: content.colorChoice != nil)
            .padding(.top, PaeoniaSpacing.space8)
            .padding(.bottom, PaeoniaSpacing.space16)
            .paeoniaReadableWidth()
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .partnerOverlayRegion(.playfield)
        .paeoniaBottomBar {
            if content.result == nil { bottomBar }
        }
    }

    /// The board in the narrow layouts. A board that bleeds takes the whole width of
    /// the screen, past the side margins, and all the height the other rows leave.
    private var boardSlot: some View {
        board
            .frame(
                maxWidth: boardBleeds ? .infinity : BoardGameMetrics.maxBoard,
                maxHeight: boardBleeds ? .infinity : nil
            )
            .contentMargins(for: .container, edges: boardBleeds ? [] : .horizontal)
            // A board that bleeds glides to its new space on its own. At accessibility
            // sizes the column scrolls, and the board stays put.
            .modifier(BoardGameGlide(isEnabled: !boardBleeds && !reduceMotion && !dynamicTypeSize.isAccessibilitySize))
    }

    private var bottomBar: some View {
        ZStack(alignment: .bottom) {
            // Holds the room of the away line, and of the invite under a board that
            // bleeds, so the rows above stay put while they come and go. At accessibility
            // sizes the column scrolls instead.
            if !dynamicTypeSize.isAccessibilitySize {
                heldBottomRoom
            }
            bottomStack
                // The banner comes down to what shows, not to the room held for it.
                .paeoniaBannerBottomEdge(isActive: boardBleeds)
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.vertical, PaeoniaSpacing.space8)
        .paeoniaReadableWidth()
        // Clear over a fixed column, so a board gliding up out of the result panel's
        // way shows behind the panel instead of being cut off. Content that scrolls
        // under the bar at accessibility sizes needs the cover.
        .background(dynamicTypeSize.isAccessibilitySize ? Color.paeoniaBackgroundSecondary : .clear)
    }

    /// The invite and the away line, hidden, for the room they take.
    private var heldBottomRoom: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            if boardBleeds {
                GameInviteButton(invite: .sent(until: .now), partnerName: content.partner.name, send: {})
            }
            BoardGameAwayLine(partnerName: content.partner.name)
        }
        .hidden()
        .accessibilityHidden(true)
    }

    // MARK: Wide

    private func wide(_ proxy: GeometryProxy) -> some View {
        let size = proxy.size
        let side = GameMetrics.squareSide(in: proxy)
        // A tall bottom, such as a result panel on a landscape phone, would leave
        // the rows above it no room. It then scrolls with them.
        let scrollsBottom = GameMetrics.scrollsActions(wideBottomHeight, in: size.height)
        let rowsHeight = wideRowsHeight + (scrollsBottom ? 0 : wideBottomHeight)
        // Keep the players, status and actions together beside the board.
        let columnHeight = min(size.height, rowsHeight > 0 ? rowsHeight : side)
        return HStack(alignment: .center, spacing: PaeoniaSpacing.space32) {
            board
                .frame(width: side, height: side)
                .partnerOverlayRegion(.playfield)
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: PaeoniaSpacing.space12) {
                        header.partnerOverlayRegion(.boardSideHeader).boardPartnerLayout()
                        colorRow.partnerOverlayRegion(.avoid)
                        stakeRow.partnerOverlayRegion(.avoid)
                        statusRow.partnerOverlayRegion(.avoid)
                        if scrollsBottom { wideBottom }
                    }
                    .padding(.vertical, PaeoniaSpacing.space8)
                    .animation(PaeoniaMotion.stateChange, value: content.stake)
                    .animation(PaeoniaMotion.stateChange, value: content.colorChoice != nil)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wideRowsHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .partnerOverlayScrollContent()
                .scrollDismissesKeyboard(.interactively)
                if !scrollsBottom { wideBottom }
            }
            .frame(width: GameMetrics.sideColumnWidth(in: proxy), height: columnHeight)
        }
        .contentMargins(for: .container, edges: .horizontal)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    private var wideBottom: some View {
        bottomStack
            .partnerOverlayRegion(.avoid)
            .padding(.vertical, PaeoniaSpacing.space12)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wideBottomHeight = $0 }
    }
}

extension BoardGameScreenLayout {
    /// A board that bleeds, with the rows over its scene: the players at the top, and
    /// the status row, the color circles and the stake over the bottom bar. The stake
    /// rises with the keyboard while the starter writes it.
    private var bleeding: some View {
        VStack(spacing: 0) {
            header.partnerOverlayRegion(.boardHeader).paeoniaReadableWidth()
            Spacer(minLength: 0)
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.vertical, PaeoniaSpacing.space8)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: PaeoniaSpacing.space12) {
                statusRow
                    .partnerOverlayRegion(.avoid)
                    .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: content.turn)
                VStack(spacing: PaeoniaSpacing.space4) {
                    colorRow
                    stakeRow
                }
                .paeoniaBannerBottomEdge(isActive: content.colorChoice != nil || content.stake != .hidden)
            }
            .contentMargins(for: .container, edges: .horizontal)
            .padding(.top, PaeoniaSpacing.space8)
            .paeoniaReadableWidth()
            .animation(PaeoniaMotion.stateChange, value: content.stake)
            .animation(PaeoniaMotion.stateChange, value: content.colorChoice != nil)
        }
        .paeoniaBottomBar(marksBannerEdge: false) { bottomBar }
        .background {
            bleedingBoard
            bleedFit
        }
        .coordinateSpace(.named(BoardGameGlide.space))
    }

    /// Where a board that bleeds fits: under the players and above the status row and
    /// the bottom bar's held room. Hidden stand-ins take the rows' room, so only the
    /// screen's size and the text size move it, never a row that comes or goes.
    private var bleedFit: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            header
                .transformPreference(BoardGameFrames.self) { $0 = [:] }
                .paeoniaReadableWidth()
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BoardGameGlide.space)) } action: {
                    bleedSlotFrame = $0
                }
            statusRow
                .paeoniaReadableWidth()
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.vertical, PaeoniaSpacing.space8)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            heldBottomRoom
                .contentMargins(for: .container, edges: .horizontal)
                .padding(.vertical, PaeoniaSpacing.space8)
        }
        .hidden()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    /// The board over the whole screen, behind the rows. It reaches as far above and
    /// below the slot as the farther edge of the screen, so the slot stays in its middle
    /// and the board fits there. Past the slot's top and bottom its scene shows behind the rows.
    private var bleedingBoard: some View {
        GeometryReader { proxy in
            let screen = proxy.frame(in: .named(BoardGameGlide.space))
            let slot = bleedSlotFrame.offsetBy(dx: -screen.minX, dy: -screen.minY)
            // ponytail: the view runs past the nearer screen edge and draws pixels nobody sees.
            // Shift the camera's lens off center instead if that costs frames on an iPad.
            let reach = max(slot.minY, screen.height - slot.maxY, 0)
            let height = slot.height + reach * 2
            if slot.height > 0 {
                board
                    .environment(\.boardFitHeight, slot.height / height)
                    .frame(width: screen.width, height: height)
                    .position(x: screen.width / 2, y: slot.midY)
                Color.clear.frame(width: screen.width, height: slot.height)
                    .boardGameFrame(.board).partnerOverlayRegion(.playfield)
                    .position(x: screen.width / 2, y: slot.midY)
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
    }

    // MARK: Bottom

    /// The bottom content, with the line that says the partner is away under it.
    fileprivate var bottomStack: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            VStack(spacing: PaeoniaSpacing.space12) {
                bottom
            }
            if content.partnerStatus == .away {
                BoardGameAwayLine(partnerName: content.partner.name)
            }
        }
        .animation(PaeoniaMotion.stateChange, value: content.partnerStatus)
        .boardControlsReady(boardIsReady)
    }
}

private extension View {
    /// Keep the rows' measured heights so the camera stays still when the table appears.
    func boardControlsReady(_ ready: Bool) -> some View {
        opacity(ready ? 1 : 0)
            .allowsHitTesting(ready)
            .accessibilityHidden(true, isEnabled: !ready)
            .animation(PaeoniaMotion.stateChange, value: ready)
    }
}

#if DEBUG
private struct BoardGameLayoutPreview: View {
    let shell: BoardGameShellContent
    @State private var draft = ""

    var body: some View {
        BoardGameScreenLayout(
            content: shell,
            stakeDraft: $draft,
            onPickColor: { _ in },
            board: { BoardGamePreviewData.board },
            bottom: {
                if let result = shell.result {
                    BoardGameResultPanel(content: result, partner: shell.partner, onPrimary: {})
                }
            }
        )
        .boardGameScoreToolbar(score: shell.score, me: shell.me, partner: shell.partner)
        .preferredColorScheme(.dark)
    }
}

#Preview("Phone, your turn") {
    NavigationStack {
        BoardGameLayoutPreview(shell: BoardGamePreviewData.shell(partnerStatus: .away))
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle("Four in a Row")
    }
}

#Preview("Starter writes a stake") {
    NavigationStack {
        BoardGameLayoutPreview(shell: BoardGamePreviewData.shell(stake: .writable))
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle("Four in a Row")
    }
}

#Preview("Ludo, pick a color") {
    NavigationStack {
        BoardGameLayoutPreview(
            shell: BoardGamePreviewData.shell(
                stake: .writable,
                colorChoice: BoardGameColorChoice(
                    colors: .standard,
                    partnerName: "Robin",
                    partnerInitial: "R"
                )
            )
        )
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle("Ludo")
    }
}

#Preview("Phone, result") {
    NavigationStack {
        BoardGameLayoutPreview(shell: BoardGamePreviewData.shell(turn: .youWon, result: BoardGamePreviewData.result()))
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle("Four in a Row")
    }
}

#Preview("Accessibility size") {
    NavigationStack {
        BoardGameLayoutPreview(shell: BoardGamePreviewData.shell(turn: .partnerTurn))
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle("Four in a Row")
    }
    .environment(\.dynamicTypeSize, .accessibility2)
}

#Preview("Wide", traits: .landscapeLeft) {
    NavigationStack {
        BoardGameLayoutPreview(shell: BoardGamePreviewData.shell(turn: .youWon, result: BoardGamePreviewData.result()))
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle("Four in a Row")
    }
}
#endif
