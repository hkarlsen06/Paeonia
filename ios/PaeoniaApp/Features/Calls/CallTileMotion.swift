import SwiftUI

/// Puts a picture on the stage and moves it: its place (`CallTilePlacement`), and the turn of a video's
/// cameras while they spin (`CallStageSpin`). Edge on, the picture jumps to where its tile was, laid out in
/// the new arrangement, and from there moves to its place with the spring that brings it round. While the
/// partner's picture makes room for this person's turning tile or takes it back, the picture that shrinks
/// waits for the one that grows to cover its place, so the stage's background never shows between them.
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
    /// The picture was closed before the change that lays it out now.
    @State private var wasClosed = false

    func body(content: Content) -> some View {
        let shrinks = cell.size.width * cell.size.height < sizeBefore.width * sizeBefore.height
        content
            .modifier(CallTilePlacement(
                center: center, size: cell.size, degrees: degrees, corners: cell.corners,
                isOutlined: !isBig || cell.isInset, layer: isBig ? 0 : 1, trade: cell.trade))
            .transaction(value: isSplit) { transaction in
                if shrinks { transaction.animation = transaction.animation?.delay(PaeoniaMotion.callGiveWayDelay) }
            }
            .transaction { transaction in
                // A closed picture has nothing to show. Moved with the others, its line across one tile shape
                // turned into a line across the other through a whole picture of its empty lane.
                if spin.isHeld || cell.isClosed && wasClosed { transaction.animation = nil }
            }
            .modifier(spin)
            .onChange(of: cell.size, initial: true) { sizeBefore = cell.size }
            .onChange(of: cell.isClosed, initial: true) { wasClosed = cell.isClosed }
    }
}
