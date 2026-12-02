import SwiftUI
import Testing
@testable import PaeoniaApp

struct ThreadChatMenuPlacementTests {
    /// An iPhone in portrait: 59 pt status bar, 34 pt home indicator.
    private func input(
        rowY: CGFloat,
        rowHeight: CGFloat = 60,
        side: ThreadChatMenuContent.Side = .leading,
        keyboard: CGFloat = 0,
        showsBelow: Bool = true
    ) -> ThreadChatMenuPlacement.Input {
        .init(
            container: CGSize(width: 390, height: 844),
            safeArea: EdgeInsets(top: 59, leading: 0, bottom: max(34, keyboard), trailing: 0),
            row: CGRect(x: 0, y: rowY, width: 390, height: rowHeight),
            side: side,
            bubbleInset: side == .leading ? 56 : 12,
            reactions: CGSize(width: 280, height: 44),
            time: CGSize(width: 90, height: 16),
            actions: CGSize(width: 208, height: 140),
            showsBelow: showsBelow
        )
    }

    @Test func aRowWithRoomAroundItStaysWhereItIs() {
        let placement = ThreadChatMenuPlacement.place(input(rowY: 300))
        #expect(placement.row.minY == 300)
        #expect(placement.reactions.maxY < placement.row.minY)
        #expect(placement.actions.minY > placement.time.maxY)
        #expect(placement.contentHeight == 844)
    }

    @Test func aRowNearTheTopMovesDownSoItsEmojiClearTheStatusBar() {
        let placement = ThreadChatMenuPlacement.place(input(rowY: 70))
        #expect(placement.reactions.minY == 59 + ThreadChatMenuPlacement.margin)
        #expect(placement.contentHeight == 844)
    }

    @Test func aRowNearTheBottomMovesUpSoItsActionsClearTheHomeIndicator() {
        let placement = ThreadChatMenuPlacement.place(input(rowY: 700))
        #expect(placement.actions.maxY == 844 - 34 - ThreadChatMenuPlacement.margin)
        #expect(placement.row.minY < 700)
    }

    @Test func aStackTallerThanTheScreenStartsUnderTheStatusBarAndScrolls() {
        let placement = ThreadChatMenuPlacement.place(input(rowY: 100, rowHeight: 700))
        #expect(placement.reactions.minY == 59 + ThreadChatMenuPlacement.margin)
        #expect(placement.contentHeight == placement.actions.maxY + ThreadChatMenuPlacement.margin + 34)
        #expect(placement.contentHeight > 844)
    }

    @Test func withTheEmojiKeyboardTheRowSitsOnTheKeyboard() {
        let keyboard: CGFloat = 336
        let placement = ThreadChatMenuPlacement.place(input(rowY: 500, keyboard: keyboard, showsBelow: false))
        #expect(placement.row.maxY == 844 - keyboard - ThreadChatMenuPlacement.margin)
        #expect(placement.contentHeight == 844)
    }

    @Test func emojiAndActionsLineUpWithTheBubblesSide() {
        let partner = ThreadChatMenuPlacement.place(input(rowY: 300, side: .leading))
        #expect(partner.reactions.minX == 56)
        #expect(partner.actions.minX == 56)

        let own = ThreadChatMenuPlacement.place(input(rowY: 300, side: .trailing))
        #expect(abs(own.reactions.maxX - (390 - 12)) < 0.001)
        #expect(abs(own.actions.maxX - (390 - 12)) < 0.001)
        #expect(abs(own.time.maxX - (390 - 12)) < 0.001)
    }
}
