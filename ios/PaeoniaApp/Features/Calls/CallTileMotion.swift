import SwiftUI

/// Puts a picture on the stage and moves it: its place (`CallTilePlacement`), and the turn of this
/// person's own cameras while they spin (`CallStageSpin`). The picture jumps to its new place while the
/// spin has it edge on, so nothing moves under it, and the turn itself keeps the stage's animation.
/// While the partner's picture opens into their two cameras or closes again, the picture that shrinks waits for
/// the one that grows to cover its place, so the stage's background never shows between them.
struct CallTileMotion: ViewModifier {
    let cell: CallStageLayout.VideoTile
    /// Where the picture sits on screen, with any drag.
    let center: CGPoint
    /// How far the phone is turned.
    let degrees: Double
    let isBig: Bool
    let spin: CallTileSpin
    /// The partner's picture shows their two cameras, which changes as it opens or closes.
    let isSplit: Bool

    /// What the picture's size was before the change that lays it out now, zero until it has one.
    @State private var sizeBefore = CGSize.zero

    func body(content: Content) -> some View {
        let shrinks = cell.size.width * cell.size.height < sizeBefore.width * sizeBefore.height
        content
            .modifier(CallTilePlacement(
                center: center, size: cell.size, degrees: degrees, cornerRadius: cell.cornerRadius,
                isOutlined: !isBig || cell.isInset, layer: isBig ? 0 : 1, trade: cell.trade))
            .transaction(value: isSplit) { transaction in
                if shrinks { transaction.animation = transaction.animation?.delay(PaeoniaMotion.callGiveWayDelay) }
            }
            .transaction { transaction in
                if spin.isTurning { transaction.animation = nil }
            }
            .modifier(spin)
            .onChange(of: cell.size, initial: true) { sizeBefore = cell.size }
    }
}
