import Foundation

extension PiccanteViewModel {
    var canSniffSelection: Bool {
        guard let game, let userID, let selected, canAct else { return false }
        return PiccanteRules.canSniff(selected, in: game, userID: userID)
    }
    func act(_ action: PiccanteAction, size: Int? = nil, tile: Int? = nil) async {
        guard let game, let userID, !isSaving else { return }
        let chosen = tile ?? selected
        if action == .seen, !noteRevealed { return }
        if action == .hide, chosen == nil || !PiccanteRules.validNote(note) { return }
        if action == .bite, chosen.map({ PiccanteRules.canBite($0, in: game, userID: userID) }) != true { return }
        if action == .sniff, chosen.map({ PiccanteRules.canSniff($0, in: game, userID: userID) }) != true { return }
        let move = PiccanteMove(
            action: action, gameID: game.id, gameNumber: game.gameNumber,
            expectedVersion: game.version, tile: action == .hide || action == .bite || action == .sniff ? chosen : nil,
            // A hide names the box size, which the encrypted hide commits to.
            size: action == .hide ? game.size : size,
            note: action == .hide && !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? note.trimmingCharacters(in: .whitespacesAndNewlines) : nil)
        if action == .bite {
            PaeoniaHaptics.selection()
        }
        isSaving = true
        defer { isSaving = false }
        let operation = dependencies.operationProvider.makeOperation()
        if action == .sniff {
            await sniff(move, in: game, userID: userID, operation: operation)
            return
        }
        do {
            try await dependencies.pendingOperationStore.enqueue(
                PendingSyncOperationRequest(
                    ownerUserID: userID,
                    operation: operation, operationKind: action.pendingKind,
                    idempotencyScope: "piccante:\(game.id):\(game.gameNumber):\(action.rawValue):\(game.version)",
                    requestData: try JSONEncoder().encode(move)))
            if action == .seen || action == .rematch { deferredResult = game.gameNumber }
            if action == .hide {
                note = ""
                PaeoniaHaptics.selection()
                GameSound.piccanteHide.play()
            }
            await reload()
            LocalStoreChanges.post(.games, ownerUserID: userID)
            if let sync { Task { await sync() } }
        } catch { notice = .couldNotSaveMove }
    }
    private func sniff(
        _ move: PiccanteMove, in game: RemotePiccanteGame, userID: UUID, operation: SyncClientOperation
    ) async {
        do {
            let loaded = try await dependencies.piccanteGateway.sendPiccante(move, operation: operation)
            await dependencies.piccanteCache.saveState(loaded, ownerUserID: userID)
            sniffedAtBite = game.bites.count
            PaeoniaHaptics.selection()
            GameSound.piccanteSniff.play()
            await reload()
        } catch { notice = .piccanteSniffFailed(PaeoniaFailure(error)) }
    }
    func continueResult() async {
        guard let game else { return }
        await act(.seen)
        deferredResult = game.gameNumber
        await reload()
    }
    /// "Try again" when a send failed on a working connection.
    func retry() async {
        await dependencies.pendingOperationStore.endRetryDelays(
            ofMoves: PiccanteAction.allCases.map(\.pendingKind), for: userID
        )
        await sync?()
        await refresh()
    }
}
