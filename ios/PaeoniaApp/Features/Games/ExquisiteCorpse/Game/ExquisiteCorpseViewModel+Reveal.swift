import PencilKit
import SwiftUI

// The reveal: getting the four drawings of the finished figure onto the phone,
// and moving past it.
//
// This person's own parts are on the phone already. The submit handler keeps each
// one under the asset id the server gave it, and a part still queued carries its
// drawing. Only the partner's parts are downloaded.
extension ExquisiteCorpseViewModel {
    // MARK: - Content

    /// Builds the content for the finished figure from the drawings that are on
    /// the phone. Drawings that are still loading are nil, and the reveal waits
    /// with the folded paper until all four are there.
    func updateReveal(_ resolution: ExquisiteCorpseResolution) {
        guard resolution.phase == .reveal, let figure = resolution.figure else {
            if revealFigureID != nil {
                resetReveal()
            }
            return
        }
        if revealFigureID != figure.id {
            resetReveal()
            revealFigureID = figure.id
            if nameDraftFigureID != figure.id {
                nameDraftFigureID = figure.id
                nameDraft = ""
            }
        }
        for remote in figure.parts {
            guard let kind = remote.kind, revealDrawings[kind] == nil, let drawing = drawingOnPhone(for: remote) else {
                continue
            }
            revealDrawings[kind] = drawing
        }
        publishRevealContent(of: figure)
    }

    /// The part's drawing when this phone has it: a queued part of this person's,
    /// or a file kept under the part's asset id.
    private func drawingOnPhone(for remote: RemoteExquisiteCorpsePart) -> PKDrawing? {
        if let queued = pending.parts.first(where: { $0.partID == remote.id }),
           let drawing = try? PKDrawing(data: queued.drawing.data) {
            return drawing
        }
        let use = GameDrawingUse.corpseDrawing(partID: remote.id, drawerID: remote.drawerUserID)
        guard let assetID = remote.drawingMediaAssetID,
              let download = GameDrawingDownload(
                  assetID, use: use, store: dependencies.drawingStore, transfer: dependencies.drawingTransfer
              ), let data = download.cached(), let drawing = try? PKDrawing(data: data), download.isCurrent
        else { return nil }
        return drawing
    }

    private func publishRevealContent(of figure: RemoteExquisiteCorpseFigure) {
        guard let userID = currentUserID else { return }
        let parts = ExquisiteCorpsePartKind.allCases.compactMap { kind -> ExquisiteCorpseRevealContent.Part? in
            guard let remote = figure.part(at: kind.rawValue) else { return nil }
            let isMine = remote.drawerUserID == userID
            return ExquisiteCorpseRevealContent.Part(
                kind: kind,
                drawing: revealDrawings[kind],
                drawerIsMe: isMine,
                drawer: isMine ? me : partner,
                idea: remote.idea?.text,
                accessibilityText: figure.isFinished
                    ? pending.parts.last(where: { $0.partID == remote.id })?.drawing.accessibilityText
                        ?? remote.drawingAccessibilityText
                    : nil,
                editingTarget: figure.isFinished && isMine ? .exquisiteCorpse(partID: remote.id) : nil
            )
        }
        let content = ExquisiteCorpseRevealContent(
            figureID: figure.id,
            number: figure.number,
            naming: naming(of: figure),
            parts: parts,
            partnerName: partnerName,
            nextIsMine: figure.startsNextFigure(userID),
            startsSettled: lastSettledRevealFigureID == figure.id
        )
        revealContent = content
        isLoadingReveal = !content.isReady && !loadingRevealAssets.isEmpty
        // A failure stays on screen while the next try runs, so the screen does not flicker.
        revealLoadFailed = !content.isReady && !failedRevealAssets.isEmpty
    }

    // MARK: - Downloads

    /// Downloads the drawings of the reveal that are not on the phone. It waits
    /// while the screen is closed or the app is in the background. A drawing that
    /// failed is tried again on the next state change, so a phone that was
    /// offline recovers.
    func loadRevealDrawingsIfNeeded() {
        guard isActive, !isStopped, phase == .reveal, let figure, figure.id == revealFigureID,
              let userID = currentUserID else { return }
        var changed = false
        for remote in figure.parts {
            guard let kind = remote.kind, revealDrawings[kind] == nil,
                  let assetID = remote.drawingMediaAssetID,
                  !loadingRevealAssets.contains(assetID)
            else { continue }
            let transfer = dependencies.drawingTransfer
            let use = GameDrawingUse.corpseDrawing(partID: remote.id, drawerID: remote.drawerUserID)
            changed = true
            guard let download = GameDrawingDownload(
                assetID, use: use, store: dependencies.drawingStore, transfer: transfer
            ) else {
                failedRevealAssets.insert(assetID)
                continue
            }
            loadingRevealAssets.insert(assetID)
            let figureID = figure.id
            revealTasks[assetID] = Task { [weak self] in
                let data = try? await transfer.downloadDrawing(mediaAssetID: assetID, use: use)
                guard !Task.isCancelled else { return }
                self?.finishRevealDownload(
                    download, kind: kind, figureID: figureID, owner: userID, data: data
                )
            }
        }
        if changed {
            publishRevealContent(of: figure)
        }
    }

    private func finishRevealDownload(
        _ download: GameDrawingDownload, kind: ExquisiteCorpsePartKind, figureID: UUID, owner: UUID, data: Data?
    ) {
        // A fetch that outlived its figure writes nothing.
        let assetID = download.assetID
        guard revealFigureID == figureID, loadingRevealAssets.contains(assetID) else { return }
        loadingRevealAssets.remove(assetID)
        revealTasks[assetID] = nil
        isLoadingReveal = !loadingRevealAssets.isEmpty
        guard currentUserID == owner, let figure, figure.id == figureID,
              let part = figure.part(at: kind.rawValue), part.drawingMediaAssetID == assetID,
              download.use == .corpseDrawing(partID: part.id, drawerID: part.drawerUserID) else { return }
        if download.isCurrent, let data, let drawing = try? PKDrawing(data: data), download.keep(data) {
            revealDrawings[kind] = drawing
            failedRevealAssets.remove(assetID)
        } else {
            failedRevealAssets.insert(assetID)
        }
        publishRevealContent(of: figure)
    }

    /// "Try again" on a reveal whose drawings could not be fetched.
    func retryLoadingReveal() {
        failedRevealAssets = []
        revealLoadFailed = false
        loadRevealDrawingsIfNeeded()
    }

    func cancelRevealLoads() {
        for task in revealTasks.values {
            task.cancel()
        }
        revealTasks = [:]
        loadingRevealAssets = []
        isLoadingReveal = false
    }

    func resetReveal() {
        cancelRevealLoads()
        revealFigureID = nil
        revealDrawings = [:]
        failedRevealAssets = []
        revealContent = nil
        revealLoadFailed = false
    }

    // MARK: - Moving on

    /// Keeps the finished creature on reopening without moving past it.
    func revealDidSettle(figureID: UUID) async {
        guard phase == .reveal, figure?.id == figureID, revealContent?.isReady == true,
              lastSettledRevealFigureID != figureID, let userID = currentUserID
        else { return }
        await cache.recordSettledReveal(figureID: figureID, ownerUserID: userID)
        guard currentUserID == userID else { return }
        await reload()
    }

    /// Who names the figure, with a name queued on this phone applied.
    private func naming(of figure: RemoteExquisiteCorpseFigure) -> ExquisiteCorpseNaming {
        pending.applyingQueuedName(to: figure).naming(for: currentUserID)
    }

    /// Leaves the reveal for the next turn. The "I have seen this" mark is saved on
    /// the phone first, so the screen moves on at once without the network. The
    /// server keeps it per person, so a second phone and a fresh install do not
    /// show the same figure again. The partner who drew the feet names the
    /// creature first, and the name goes with the mark.
    func continueFromReveal() async {
        guard phase == .reveal, let figure, !isContinuing, !pending.hasRevealSeen(figureID: figure.id),
              naming(of: figure).allowsContinue(draft: nameDraft)
        else { return }
        isContinuing = true
        defer { isContinuing = false }
        let name = naming(of: figure).nameToSend(draft: nameDraft)
        let payload = ExquisiteCorpseRevealSeenPayload(figureID: figure.id, name: name, createdAt: dependencies.now())
        await enqueue(
            .exquisiteCorpseRevealSeen,
            scope: "exquisite-corpse-reveal-seen:\(figure.id.uuidString.lowercased())",
            payload: payload
        )
    }
}
