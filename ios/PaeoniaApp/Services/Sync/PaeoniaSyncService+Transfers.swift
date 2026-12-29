import Foundation

/// The writes whose files iOS sends (`UploadTransfers`).
extension PaeoniaSyncService {
    func watch(_ transfers: UploadTransfers) -> [Task<Void, Never>] {
        let ends = transfers.ends()
        // Every way to take a write back, replace it or give up on it posts this.
        let changes = LocalStoreChanges.changes(in: .pendingOperations)
        return [
            Task { [weak self] in
                for await _ in ends { await self?.scheduleSync(reason: .localChange) }
            },
            Task { [weak self] in
                await self?.stopTransfersWithoutWrite()
                for await _ in changes { await self?.stopTransfersWithoutWrite() }
            }
        ]
    }

    /// Runs the queue in an app without a screen. Leaves the service as it was, so the root starts it as usual when
    /// the person opens the app.
    func sendWhileClosed(as session: SyncSession, within limit: Duration) async {
        let isIdle = !hasStarted
        if self.session == nil { configure(session: session) }
        guard self.session?.userID == session.userID, self.session?.activeCoupleID == session.activeCoupleID else {
            return
        }
        await stopTransfersWithoutWrite()
        await sendUntilNothingIsUnderway(within: limit, isClosed: true)
        if isIdle, !isWatching { stop() }
    }

    /// Stops the files of writes that will not be sent, such as a message the person took back.
    func stopTransfersWithoutWrite() async {
        guard let transfers, let owner = session?.userID else { return }
        await transfers.restore()
        let underway = transfers.operationsUnderway(owner: owner)
        guard !underway.isEmpty else { return }
        var waiting: Set<UUID> = []
        for kind in SyncPendingOperationKind.allCases {
            guard let writes = try? await pendingOperationStore.operationsForMediaRetention(
                ownerUserID: owner, kind: kind
            ) else { return }
            for write in writes where write.status != .refused && write.status != .unconfirmed {
                waiting.insert(write.operation.id)
            }
        }
        let abandoned = underway.subtracting(waiting)
        if !abandoned.isEmpty { await transfers.cancel(abandoned) }
    }
}
