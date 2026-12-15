import Foundation

/// A captured download is valid only for the same use and verified reader.
/// The generation also changes on a purge or a lock and unlock of that same account.
nonisolated struct GameDrawingDownload: Sendable {
    let assetID: UUID
    let use: GameDrawingUse
    let cacheID: UUID
    private let store: any GameDrawingStoring
    private let transfer: any GameDrawingTransferring
    private let generation: Int

    init?(
        _ assetID: UUID, use: GameDrawingUse, store: any GameDrawingStoring, transfer: any GameDrawingTransferring
    ) {
        let generation = store.downloadGeneration
        guard let cacheID = transfer.cacheID(for: assetID, use: use),
              generation == store.downloadGeneration else { return nil }
        self.assetID = assetID
        self.use = use
        self.cacheID = cacheID
        self.store = store
        self.transfer = transfer
        self.generation = generation
    }

    var isCurrent: Bool {
        !Task.isCancelled && transfer.cacheID(for: assetID, use: use) == cacheID
            && store.downloadGeneration == generation
    }

    func cached() -> Data? {
        guard isCurrent, let data = store.downloadedDrawing(mediaAssetID: cacheID), isCurrent else { return nil }
        return data
    }

    func keep(_ data: Data) -> Bool {
        isCurrent && store.saveDownloadedDrawing(data, mediaAssetID: cacheID, ifCurrent: generation) && isCurrent
    }
}
