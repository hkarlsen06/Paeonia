import Foundation

/// A game view model that saves each move in the pending operations before it is sent.
protocol GameMoveSaving: AnyObject {
    var dependencies: GamesDependencies { get }
    var currentUserID: UUID? { get }
    var syncAfterLocalChange: (@MainActor @Sendable () async -> Void)? { get }
    var notice: GamesNotice? { get set }

    func reload() async
}

extension GameMoveSaving {
    /// Saves a move in the pending operations, shows its effect, and nudges the
    /// sync to send it now. Returns false when it could not be saved.
    @discardableResult
    func enqueue(
        _ kind: SyncPendingOperationKind,
        scope: String,
        payload: some Encodable,
        operation: SyncClientOperation? = nil,
        privacyToken: LocalPrivacyWriteGuard.Token? = nil
    ) async -> Bool {
        guard let userID = currentUserID, let data = try? JSONEncoder().encode(payload) else { return false }
        do {
            try await dependencies.pendingOperationStore.enqueue(
                PendingSyncOperationRequest(
                    ownerUserID: userID,
                    operation: operation ?? dependencies.operationProvider.makeOperation(),
                    operationKind: kind,
                    idempotencyScope: scope,
                    requestData: data,
                    privacyToken: privacyToken
                )
            )
        } catch {
            notice = .couldNotSaveMove
            return false
        }
        await reload()
        if let sync = syncAfterLocalChange {
            Task { await sync() }
        }
        return true
    }
}
