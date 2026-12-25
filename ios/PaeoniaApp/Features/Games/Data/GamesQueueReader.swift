import Foundation

/// Reads one person's queued writes for a game, and notes whether a waiting move
/// has had a try that did not get through.
nonisolated struct GamesQueueReader {
    let store: any PendingSyncOperationPersisting
    let ownerUserID: UUID
    /// The last send of a move failed while the phone had a connection.
    private(set) var lastSendFailedWhileOnline = false
    /// A waiting move has had a try that did not get through, for any reason.
    private(set) var hasFailedMoveAttempt = false

    init(store: any PendingSyncOperationPersisting, ownerUserID: UUID) {
        self.store = store
        self.ownerUserID = ownerUserID
    }

    /// The payloads of one kind that are still in flight, oldest first. Payloads
    /// that fail to decode are skipped. Throws when the queue cannot be read. The
    /// caller must not treat that as an empty queue, or a queued move looks lost.
    /// Pass false for `isMove` to read a seen mark, whose failed sends don't count.
    mutating func read<Payload: Decodable>(
        _ kind: SyncPendingOperationKind,
        isMove: Bool = true
    ) async throws -> [Payload] {
        let operations = try await store.inFlightOperations(ownerUserID: ownerUserID, kind: kind)
        if isMove, operations.contains(where: \.failedWhileOnline) {
            lastSendFailedWhileOnline = true
        }
        if isMove, operations.contains(where: \.hasFailedAttempt) {
            hasFailedMoveAttempt = true
        }
        let decoder = JSONDecoder()
        return operations.compactMap { operation in
            operation.requestData.flatMap { try? decoder.decode(Payload.self, from: $0) }
        }
    }
}
