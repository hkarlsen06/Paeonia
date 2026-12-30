import Foundation

nonisolated extension PendingSyncOperationSnapshot {
    /// The part of a queued message that says where it goes. The files in it can be large.
    private struct Place: Decodable {
        let subject: ThreadChatSubject
        let coupleID: UUID
        let voice: Presence?
        let attachments: Presence?

        struct Presence: Decodable {}

        var hasFiles: Bool { voice != nil || attachments != nil }
    }

    /// Files that iOS has not had yet, for `startsFilesEarly`. A film that ran out of time may have shared a slow
    /// connection with the others, so it waits for its turn and goes alone.
    var hasNewFiles: Bool {
        lastFailureKind != .uploading && lastFailureKind != .cutShort && place?.hasFiles == true
    }

    private var place: Place? { requestData.flatMap { try? JSONDecoder().decode(Place.self, from: $0) } }

    /// The server puts messages in the order they arrive. So a text the person sent after a film waits while the film
    /// is on its way, and one after a media answer waits for the answer, which the server wants first.
    func waitsForFilesSentBefore(in context: SyncContext) async throws -> Bool {
        let store = context.pendingOperationStore
        lazy var place = place
        for kind in [SyncPendingOperationKind.createChatThreadWithMessage, .sendThreadMessage, .submitDailyAnswer] {
            for write in try await store.inFlightOperations(ownerUserID: ownerUserID, kind: kind)
            where write.goes(before: self) {
                guard let place, write.belongs(to: place) else { continue }
                // The person took it back, so nothing of it will be in the chat.
                guard try await store.deletions(of: write).isEmpty else { continue }
                try await store.hurry(write)
                return true
            }
        }
        return false
    }

    /// Whether this message has files and goes to `place`, or is the answer that the chat there is about.
    private func belongs(to place: Place) -> Bool {
        if operationKind == .submitDailyAnswer {
            guard case let .question(id) = place.subject else { return false }
            return answersQuestion(id)
        }
        guard let own = self.place, own.hasFiles else { return false }
        return own.subject == place.subject && own.coupleID == place.coupleID
    }

    private func answersQuestion(_ id: UUID) -> Bool {
        idempotencyScope == "daily-answer:\(id.uuidString.lowercased())"
    }
}

extension PendingSyncOperationPersisting {
    /// Something waits for `write`, and the connection may be back, so its turn is now. One that has just failed keeps
    /// its delay.
    func hurry(_ write: PendingSyncOperationSnapshot) async throws {
        guard (write.lastAttemptAt ?? .distantPast).timeIntervalSinceNow < -5 else { return }
        try await endRetryDelay(clientOperationID: write.operation.id)
    }
}
