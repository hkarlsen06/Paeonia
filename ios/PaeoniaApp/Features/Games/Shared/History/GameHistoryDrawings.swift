import PencilKit
import UIKit

/// Reads the drawings of finished rounds or figures for a game's history, such as
/// "Our drawings". A drawing already on the phone loads from disk. Any other one
/// downloads through the same path the game uses and stays on the phone, so the
/// screen works offline for the drawings it showed before.
nonisolated struct GameHistoryDrawings: Sendable {
    let store: any GameDrawingStoring
    let transfer: any GameDrawingTransferring

    /// The `.pkdrawing` bytes. Nil when the phone has no copy and the download fails.
    func data(for mediaAssetID: UUID, use: GameDrawingUse) async -> Data? {
        guard let read = GameDrawingDownload(mediaAssetID, use: use, store: store, transfer: transfer)
        else { return nil }
        return await data(read)
    }

    private func data(_ read: GameDrawingDownload) async -> Data? {
        if let kept = read.cached() { return kept }
        guard read.isCurrent,
              let downloaded = try? await transfer.downloadDrawing(mediaAssetID: read.assetID, use: read.use),
              read.keep(downloaded)
        else { return nil }
        return downloaded
    }

    @concurrent
    func drawing(for mediaAssetID: UUID, use: GameDrawingUse) async -> PKDrawing? {
        guard let read = GameDrawingDownload(mediaAssetID, use: use, store: store, transfer: transfer),
              let data = await data(read), let drawing = try? PKDrawing(data: data), read.isCurrent else { return nil }
        return drawing
    }

    /// The thumbnail from memory, or one rendered off the main actor.
    func thumbnail(for mediaAssetID: UUID, use: GameDrawingUse) async -> UIImage? {
        guard let read = GameDrawingDownload(mediaAssetID, use: use, store: store, transfer: transfer)
        else { return nil }
        let thumbnail = await GameDrawingThumbnails.thumbnail(for: read.cacheID) { await data(read) }
        return read.isCurrent ? thumbnail : nil
    }
}
