import SwiftUI
import Testing
@testable import PaeoniaApp

@MainActor
struct CallTurnedHUDTests {
    private final class Seen { var turn: CallTurn? }

    private struct Probe: View {
        @Environment(\.callTurn) private var turn
        let seen: Seen

        var body: some View {
            seen.turn = turn
            return Color.clear.frame(width: 10, height: 10)
        }
    }

    /// The HUD turns its whole layer, so a symbol in it that turned again would lie sideways.
    @Test(arguments: [CallTurn.left, .right])
    func aTurnedHUDIsTheOnlyTurnOfWhatItHolds(turn: CallTurn) {
        let title = Seen(), buttons = Seen()
        let hud = CallTurnedHUD(
            turn: turn, bar: CGRect(x: 21, y: 21, width: 400, height: 44), showsHUD: true, hasScrim: false,
            title: { Probe(seen: title) }, buttons: { Probe(seen: buttons) }
        )
        .environment(\.callTurn, turn)
        .frame(width: 400, height: 800)
        _ = ImageRenderer(content: hud).uiImage

        #expect(title.turn == CallTurn.none)
        #expect(buttons.turn == CallTurn.none)
    }

    @Test func anotherVideoInAPreviewMeansTheCameraIsNotAlone() {
        #expect(CallStage(main: .local, previews: []).isAlone(.local))
        #expect(!CallStage(main: .local, previews: [.partner]).isAlone(.local))
        #expect(!CallStage(main: .partner, second: .local, previews: []).isAlone(.local))
    }
}
