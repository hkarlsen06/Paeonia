import Foundation
import PencilKit

/// The partner's widget drawing, ready to unwrap. The drawing is at the canonical
/// game canvas size, which is what the replay plays at.
nonisolated struct PostPairingGift: Sendable {
    let drawing: PKDrawing
    var accessibilityText: String?
}

/// What came of loading the partner's drawing.
nonisolated enum PostPairingGiftLoad: Sendable {
    /// The widget has no drawing, or the drawing on it is this person's own.
    case none
    case ready(PostPairingGift)
    /// The partner made a drawing, but it did not download.
    case failed(PaeoniaFailure)
}

/// Reads the partner's drawing for the first day sequence. It never throws, so a
/// failure ends the sequence instead of blocking it.
nonisolated protocol PostPairingDataLoading: Sendable {
    func partnerGift(partnerUserID: UUID) async -> PostPairingGiftLoad
}

nonisolated struct LivePostPairingDataLoader: PostPairingDataLoading {
    var gateway: any WidgetCanvasGateway = WidgetDrawingHistoryFactory.makeGateway()
    var downloader: any WidgetPayloadDownloading = URLSessionWidgetPayloadDownloader()

    func partnerGift(partnerUserID: UUID) async -> PostPairingGiftLoad {
        // Without the canvas state there is no telling whether a gift exists, so
        // a failure here ends the sequence quietly.
        guard let state = try? await gateway.getCanvasState(),
              state.activeRevisionAuthorUserID == partnerUserID,
              state.activeRevisionID != nil,
              let mediaAssetID = state.payloadMediaAssetID
        else {
            return .none
        }

        do {
            guard let url = try await gateway.signedPayloadURL(mediaAssetID: mediaAssetID) else {
                return .failed(.other)
            }
            let data = try await downloader.download(from: url)
            let drawing = try PKDrawing(data: data)
            // Widget drawings keep the size of the canvas they were drawn on.
            let side = state.bounds?.canvasSide ?? Double(WidgetDrawingViewModel.fallbackCanvasSide)
            return .ready(PostPairingGift(
                drawing: drawing.scaled(fromSide: CGFloat(side), toSide: GameCanvas.canonicalSide),
                accessibilityText: state.bounds?.accessibilityText
            ))
        } catch {
            return .failed(PaeoniaFailure(error))
        }
    }
}
