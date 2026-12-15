import Foundation
import PencilKit

/// The partner's widget drawing, ready to unwrap. The drawing is at the canonical
/// game canvas size, which is what the replay plays at.
nonisolated struct PostPairingGift: Sendable {
    let drawing: PKDrawing
    var revisionID: UUID?
    var accessibilityText: String?
    /// This person made a first drawing before joining. It sits above the partner's on
    /// the canvas, or waits on this phone for the couple's widget sync to send it. Either
    /// way the partner gets it, and drawing one back would ask for it twice.
    var drewBeforeJoining = false
}

/// What came of loading the partner's drawing.
nonisolated enum PostPairingGiftLoad: Sendable {
    /// The canvas has no drawing from the partner.
    case none
    case ready(PostPairingGift)
    /// The partner made a drawing, but it did not download.
    case failed(PaeoniaFailure)
}

/// Reads the partner's drawing for the first day sequence. It never throws, so a
/// failure ends the sequence instead of blocking it.
nonisolated protocol PostPairingDataLoading: Sendable {
    func partnerGift(partnerUserID: UUID, currentUserID: UUID) async -> PostPairingGiftLoad
}

nonisolated struct LivePostPairingDataLoader: PostPairingDataLoading {
    var gateway: any WidgetCanvasGateway = WidgetDrawingHistoryFactory.makeGateway()
    var downloader: any WidgetPayloadDownloading = URLSessionWidgetPayloadDownloader()
    var pendingUploads: WidgetPendingUploadStore = .shared

    /// A person who joins with their own drawing on the canvas has it on top of the
    /// partner's, so the gift sits a revision or two down.
    private static let revisionsToSearch = 5

    func partnerGift(partnerUserID: UUID, currentUserID: UUID) async -> PostPairingGiftLoad {
        // A first drawing needs a subscription to reach the server before pairing, so one
        // made on the way to the paywall is still waiting here. Read before the canvas: the
        // marker clears only once the drawing is on the canvas, so one of the two shows it.
        let firstDrawingWaits = pendingUploads.pendingSnapshot?.isFirstDay == true
        // Without the canvas and its newest revisions there is no telling whether a
        // gift exists, so a failure here ends the sequence quietly.
        guard let state = try? await gateway.getCanvasState(),
              let revisions = try? await gateway.listRevisions(
                  canvasID: state.canvasID,
                  limit: Self.revisionsToSearch,
                  createdBefore: nil,
                  createdBeforeRevisionID: nil
              )
        else {
            return .none
        }
        let showable = revisions.filter { $0.payloadMediaAssetID != nil }
        guard let giftIndex = showable.firstIndex(where: { $0.authorUserID == partnerUserID }),
              let mediaAssetID = showable[giftIndex].payloadMediaAssetID
        else {
            return .none
        }
        let revision = showable[giftIndex]
        let drewBeforeJoining = firstDrawingWaits
            || showable[..<giftIndex].contains { $0.authorUserID == currentUserID }

        do {
            let reference = WidgetDrawingReference(
                revisionID: revision.revisionID, mediaAssetID: mediaAssetID, authorUserID: partnerUserID
            )
            guard let data = try await gateway.downloadPayload(reference, using: downloader) else {
                return .failed(.other)
            }
            let drawing = try PKDrawing(data: data)
            // Widget drawings keep the size of the canvas they were drawn on.
            let side = revision.bounds?.canvasSide ?? Double(WidgetDrawingViewModel.fallbackCanvasSide)
            return .ready(PostPairingGift(
                drawing: drawing.scaled(fromSide: CGFloat(side), toSide: GameCanvas.canonicalSide),
                revisionID: revision.revisionID,
                accessibilityText: revision.bounds?.accessibilityText,
                drewBeforeJoining: drewBeforeJoining
            ))
        } catch {
            return .failed(PaeoniaFailure(error))
        }
    }
}
