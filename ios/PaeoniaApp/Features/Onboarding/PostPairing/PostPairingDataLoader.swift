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
    /// The partner's drawing is on the canvas, and asking again shortly can work: their phone
    /// has not wrapped it for the couple yet, which takes a second or two after pairing or
    /// waits until that phone opens, or this phone is still switching to the couple's keys.
    case pending
    /// The canvas did not read, for a reason that can pass, such as this phone switching to
    /// the couple's keys. Nothing says yet whether there is a gift.
    case unreadable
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
        // gift exists. Right after pairing a read can fail while the keys change, so the
        // caller asks again until its own deadline.
        let revisions: [WidgetDrawingRevisionSummary]
        do {
            guard let recent = try await recentRevisions() else {
                return .none
            }
            revisions = recent
        } catch {
            return .unreadable
        }
        let showable = revisions.filter { $0.payloadMediaAssetID != nil }
        guard let giftIndex = showable.firstIndex(where: { $0.authorUserID == partnerUserID }),
              let mediaAssetID = showable[giftIndex].payloadMediaAssetID
        else {
            let awaitsShare = revisions.contains {
                $0.authorUserID == partnerUserID && $0.payloadAwaitingShare == true
            }
            return awaitsShare ? .pending : .none
        }
        let drewBeforeJoining = firstDrawingWaits
            || showable[..<giftIndex].contains { $0.authorUserID == currentUserID }
        let reference = WidgetDrawingReference(
            revisionID: showable[giftIndex].revisionID, mediaAssetID: mediaAssetID, authorUserID: partnerUserID
        )
        return await gift(reference, of: showable[giftIndex], drewBeforeJoining: drewBeforeJoining)
    }

    private func gift(
        _ reference: WidgetDrawingReference, of revision: WidgetDrawingRevisionSummary, drewBeforeJoining: Bool
    ) async -> PostPairingGiftLoad {
        do {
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
            if error is ContentProtectionError || error as? PaeoniaConvexError == .mediaNotSharedYet {
                return .pending
            }
            return .failed(PaeoniaFailure(error))
        }
    }

    /// The canvas's newest revisions, or nil when there is no canvas.
    private func recentRevisions() async throws -> [WidgetDrawingRevisionSummary]? {
        guard let state = try await gateway.getCanvasState() else {
            return nil
        }
        return try await gateway.listRevisions(
            canvasID: state.canvasID,
            limit: Self.revisionsToSearch,
            createdBefore: nil,
            createdBeforeRevisionID: nil
        )
    }
}
