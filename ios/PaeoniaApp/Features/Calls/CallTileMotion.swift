import SwiftUI

/// Puts a picture on the stage and moves it: its place (`CallTilePlacement`), and the turn of this
/// person's own cameras while they spin (`CallStageSpin`). The picture jumps to its new place while the
/// spin has it edge on, so nothing moves under it, and the turn itself keeps the stage's animation.
struct CallTileMotion: ViewModifier {
    let cell: CallStageLayout.VideoTile
    /// Where the picture sits on screen, with any drag.
    let center: CGPoint
    /// How far the phone is turned.
    let degrees: Double
    let isBig: Bool
    let spin: CallTileSpin

    func body(content: Content) -> some View {
        content
            .modifier(CallTilePlacement(
                center: center, size: cell.size, degrees: degrees, cornerRadius: cell.cornerRadius,
                isOutlined: !isBig || cell.isInset, layer: isBig ? 0 : 1, trade: cell.trade))
            .transaction { transaction in
                if spin.isTurning { transaction.animation = nil }
            }
            .modifier(spin)
    }
}
