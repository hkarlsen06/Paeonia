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

    /// Files that iOS has not had yet, for `startsFilesEarly`. A film that ran out of time still counts as sending. It
    /// may have shared a slow connection with the others, so it waits for its turn and goes alone.
    var hasNewFiles: Bool { !isSendingFiles && place?.hasFiles == true }

    private var place: Place? { requestData.flatMap { try? JSONDecoder().decode(Place.self, from: $0) } }

    /// The server puts messages in the order they arrive. So a text the person sent after a film waits while the film
    /// is on its way, and one after a media answer waits for the answer, which the server wants first.
    func waitsForFilesSentBefore(in context: SyncContext) async throws -> Bool {
        let store = context.pendingOperationStore
        var earlier: [PendingSyncOperationSnapshot] = []
        for kind in [SyncPendingOperationKind.createChatThreadWithMessage, .sendThreadMessage, .submitDailyAnswer] {
            earlier += try await store.inFlightOperations(ownerUserID: ownerUserID, kind: kind).filter {
                ($0.isSendingFiles || $0.lastFailureKind == .offline) && $0.wasMade(before: self)
            }
        }
        guard !earlier.isEmpty, let place else { return false }
        var waits = false
        for write in earlier {
            if write.operationKind == .submitDailyAnswer {
                guard case let .question(id) = place.subject, write.answersQuestion(id) else { continue }
            } else {
                guard let sent = write.place, sent.hasFiles, sent.subject == place.subject,
                      sent.coupleID == place.coupleID else { continue }
            }
            waits = true
            // The connection may be back, so its turn is now. One that has just failed keeps its delay.
            if write.lastFailureKind == .offline, (write.lastAttemptAt ?? .distantPast).timeIntervalSinceNow < -5 {
                try await store.endRetryDelay(clientOperationID: write.operation.id)
            }
        }
        return waits
    }

    private func answersQuestion(_ id: UUID) -> Bool {
        idempotencyScope == "daily-answer:\(id.uuidString.lowercased())"
    }
}
