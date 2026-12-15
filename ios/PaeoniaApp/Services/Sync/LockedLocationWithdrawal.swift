import Foundation

/// A locked launch may withdraw consent without starting the scheduler, opening
/// drafts, reading a position or subscribing to the couple's feeds.
actor LockedLocationWithdrawal {
    static let shared = LockedLocationWithdrawal()

    nonisolated struct Endpoint: Sendable {
        let currentCouple: @Sendable () async throws -> UUID?
        let submit: @Sendable (
            UUID, LocationSharingOperationPayload, SyncClientOperation
        ) async throws -> LocationSharingPreferenceUpdateResponse?
    }

    private var running: Set<UUID> = []

    func run(
        session: SyncSession,
        store: any PendingSyncOperationPersisting,
        endpoint: Endpoint,
        isCurrent: @MainActor @Sendable () async -> Bool
    ) async {
        let owner = session.userID
        guard !Task.isCancelled, session.activeCoupleID == nil,
              let couple = session.relationshipCoupleID, running.insert(owner).inserted else { return }
        defer { running.remove(owner) }

        do {
            guard let write = try await latest(in: session, store: store),
                  !write.waitsForItsRetry(in: .startup, at: Date()),
                  let withdrawal = write.locationWithdrawal(in: session),
                  await isCurrent(), !Task.isCancelled,
                  try await endpoint.currentCouple() == couple,
                  try await latest(in: session, store: store) == write,
                  await isCurrent(), !Task.isCancelled else { return }
            // Keep the original operation ID even for a send interrupted by a
            // force quit. A lost response will replay the same withdrawal.
            guard let confirmed = try await endpoint.submit(owner, withdrawal, write.operation),
                  confirmed.userID == owner, confirmed.coupleID == couple, !confirmed.isEnabled,
                  confirmed.pausedUntil == nil, await isCurrent(), !Task.isCancelled else { return }
            try await store.markSucceeded(clientOperationID: write.operation.id, at: Date())
        } catch {
            // The original remains queued for the next foreground or unlock.
        }
    }

    private func latest(
        in session: SyncSession, store: any PendingSyncOperationPersisting
    ) async throws -> PendingSyncOperationSnapshot? {
        // A later opt-in or pause supersedes an old withdrawal. Only the
        // regular, unlocked pipeline can resolve those choices.
        try await store.inFlightOperations(
            ownerUserID: session.userID, kind: .updateLocationSharingPreference
        ).last { $0.coupleID == nil || $0.coupleID == session.relationshipCoupleID }
    }
}
