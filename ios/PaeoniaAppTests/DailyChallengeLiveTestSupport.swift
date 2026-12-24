import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

// MARK: - Live feed

/// Opens one stream per subscription and lets a test push a result into the latest
/// stream for a path, like the server pushing a query update.
final class DailyPushTransport: LiveQueryTransport, @unchecked Sendable {
    private typealias Stream = (
        path: String,
        continuation: AsyncThrowingStream<LiveTransportEvent, any Error>.Continuation
    )
    private let streams = LockedBox<[Stream]>([])
    let openedPaths = LockedBox<[String]>([])
    let openedArgs = LockedBox<[[String: String]]>([])

    func updates(path: String, args: [String: String]) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        openedPaths.mutate { $0.append(path) }
        openedArgs.mutate { $0.append(args) }
        return AsyncThrowingStream { continuation in
            streams.mutate { $0.append((path, continuation)) }
        }
    }

    /// Pushes rows as plaintext JSON. Only rows without visible answers pass the live verifier this way.
    func push(_ rows: [DailyChallengeRemoteSnapshotRow], to path: String) async throws {
        try await push(wire: PaeoniaConvexClient.encoder.encode(rows), to: path)
    }

    func push(wire data: Data, to path: String) async {
        _ = await waitUntil { streams.value.contains { $0.path == path } }
        streams.value.last { $0.path == path }?.continuation.yield(.value(data))
    }

    /// Fails the newest subscription to `path`, like the server refusing it.
    func fail(_ error: any Error, to path: String) async {
        _ = await waitUntil { streams.value.contains { $0.path == path } }
        streams.value.last { $0.path == path }?.continuation.finish(throwing: error)
    }
}

/// Builds what the server sends for snapshot rows: each visible answer text sealed by its
/// author's phone through the production submit request, with the revision it was sent under.
nonisolated struct DailyAnswerSealer {
    typealias Row = [String: Any]
    private static let submit = "daily:submit_daily_answer"

    /// The scoped encryption of each answer's author, by user id.
    let authors: [UUID: PaeoniaEncryption]

    func wire(_ rows: [DailyChallengeRemoteSnapshotRow]) throws -> Data {
        let plain = try PaeoniaConvexClient.encoder.encode(rows)
        let pages = try #require(JSONSerialization.jsonObject(with: plain) as? [Row])
        let sealed = try pages.map { page -> Row in
            guard let details = page["answer_details"] as? [Row] else { return page }
            var result = page
            result["answer_details"] = try details.map(seal)
            return result
        }
        return try JSONSerialization.data(withJSONObject: sealed)
    }

    private func seal(_ detail: Row) throws -> Row {
        guard detail["can_view_answer"] as? Bool == true else { return detail }
        let author = try #require(UUID(uuidString: detail["answer_user_id"] as? String ?? ""))
        let encryption = try #require(authors[author])
        let identity = try encryption.requireIdentity()
        // Only text answers are sealed here. Any other content would otherwise reach the feed in the clear.
        let unsealed = ["selected_user_id", "selected_option", "media_accessibility_text"]
        try #require(unsealed.allSatisfy { detail[$0] == nil || detail[$0] is NSNull })
        try #require((detail["media_asset_ids"] as? [Any])?.isEmpty ?? true)
        let text = try #require(detail["text_body"] as? String)
        let operation = UUID()
        let request: Row = [
            "path": Self.submit,
            "args": [
                "p_instance_id": try #require(detail["instance_id"] as? String),
                "p_client_operation_id": operation.uuidString,
                "p_payload": [
                    "answer_id": try #require(detail["answer_id"] as? String), "text": text,
                    "expected_owner_id": identity.userID.uuidString,
                    "expected_couple_id": try #require(identity.coupleID).uuidString,
                ] as Row,
            ] as Row,
        ]
        let sent = try ContentWire.request(
            JSONSerialization.data(withJSONObject: request), path: Self.submit, encryption: encryption
        )
        let envelope = try #require(JSONSerialization.jsonObject(with: sent) as? Row)
        let payload = try #require((envelope["args"] as? Row)?["p_payload"] as? Row)
        var result = detail
        result["text_body"] = try #require(payload["text"] as? String)
        result["answer_revision"] = operation.uuidString
        return result
    }
}

final class LockedSnapshotCache: DailyChallengeSnapshotCaching, @unchecked Sendable {
    private let rows = LockedBox<[UUID: DailyChallengeRemoteSnapshotRow]>([:])
    /// Every row written, oldest first, so a test can show a row never landed.
    let saved = LockedBox<[DailyChallengeRemoteSnapshotRow]>([])

    func load(ownerUserID: UUID) -> DailyChallengeRemoteSnapshotRow? {
        rows.value[ownerUserID]
    }

    func save(_ row: DailyChallengeRemoteSnapshotRow, ownerUserID: UUID) {
        rows.mutate { $0[ownerUserID] = row }
        saved.mutate { $0.append(row) }
    }

    func clearAll() {
        rows.mutate { $0.removeAll() }
    }
}

/// Holds the shuffle request until a test opens it, like a slow network response.
actor GatedShuffleGateway: DailyChallengeGateway {
    private let response: DailyChallengeRemoteSnapshotRow
    private let knownDay: DailyChallengeRemoteSnapshotRow?
    private var started = false
    private var isOpen: Bool
    private var waiter: CheckedContinuation<Void, Never>?

    init(
        response: DailyChallengeRemoteSnapshotRow,
        knownDay: DailyChallengeRemoteSnapshotRow? = nil,
        isOpen: Bool = false
    ) {
        self.response = response
        self.knownDay = knownDay
        self.isOpen = isOpen
    }

    func hasStarted() -> Bool { started }

    func open() {
        isOpen = true
        waiter?.resume()
        waiter = nil
    }

    func shuffleQuestion(
        operation _: SyncClientOperation
    ) async throws -> DailyChallengeRemoteSnapshotRow {
        started = true
        if !isOpen {
            await withCheckedContinuation { waiter = $0 }
        }
        return response
    }

    func loadTodaySnapshot() throws -> DailyChallengeRemoteSnapshotRow { response }
    func loadSnapshot(coupleDayID _: UUID) -> DailyChallengeRemoteSnapshotRow? { knownDay }
    func startDailyChallenge(operation _: SyncClientOperation) throws -> DailyChallengeRemoteSnapshotRow { response }
    func loadHistoryQuestions() throws -> [DailyQuestionRow] { [] }
    func loadHistoryAnswerDetails() throws -> [DailyAnswerDetailRow] { [] }
    func loadCoupleStreak() throws -> CoupleStreak { .none }
    func submitAnswer(
        instanceID _: UUID,
        answerID _: UUID,
        payload _: DailyAnswerPayload,
        operation _: SyncClientOperation
    ) throws -> UUID { UUID() }
}

@MainActor
func waitForDaily(timeout: Duration = .seconds(5), _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}
