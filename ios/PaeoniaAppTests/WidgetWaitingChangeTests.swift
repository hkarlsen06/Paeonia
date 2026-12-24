import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp

/// A change that waits to be sent is on the widgets already. These are the two ways it must leave them again.
struct WidgetWaitingChangeTests {
    private let identity = EncryptionIdentity(
        userID: UUID(), deviceID: UUID(), coupleID: UUID(), partnerID: UUID(), epochID: UUID()
    )
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    /// The person has usually left the app by then, so nothing else would redraw the widgets.
    @Test func aDateTheServerRefusesForGoodLeavesTheWidgets() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let queue = InMemoryPendingSyncOperationRepository()
        let dates = FileCoupleDatesCache(directoryURL: folder)
        await dates.save(CoupleDates(), ownerUserID: identity.userID)
        try await queue.enqueue(request("One too many", couple: identity.coupleID))
        let reloads = Mutex<[SyncPendingOperationKind?]>([])
        let drain = PendingSyncOperationDrainStream(
            handlers: [SaveCountdownPendingOperationHandler(gateway: FullCountdownsGateway(), cache: dates)],
            reloadWidgets: { kind in reloads.withLock { $0.append(kind) } }
        )

        #expect(await titles(dates, queue) == ["One too many"])
        try await drain.push(context: SyncContext(
            session: SyncSession(userID: identity.userID), reason: .localChange, pendingOperationStore: queue
        ))
        #expect(await titles(dates, queue) == [])
        #expect(reloads.withLock { $0 } == [.saveCountdown])
    }

    /// Without a connection the queue can't tell who the person is with now, so it also returns what
    /// they once made for a former partner.
    @Test func aDateForAFormerCoupleStaysOffTheWidgets() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let queue = InMemoryPendingSyncOperationRepository()
        let dates = FileCoupleDatesCache(directoryURL: folder)
        await dates.save(CoupleDates(), ownerUserID: identity.userID)
        try await queue.enqueue(request("Former", couple: UUID()))
        try await queue.enqueue(request("Current", couple: identity.coupleID))

        #expect(try await queue.inFlightOperations(ownerUserID: identity.userID, kind: .saveCountdown).count == 2)
        #expect(await titles(dates, queue) == ["Current"])
    }

    private func titles(
        _ dates: FileCoupleDatesCache, _ queue: any PendingSyncOperationPersisting
    ) async -> [String]? {
        await WidgetDetailsPublisher.lists(
            for: identity, dates: dates, visits: FileVisitsCache(directoryURL: folder), waiting: queue
        ).dates?.countdowns.map(\.title)
    }

    private func request(_ title: String, couple: UUID?) throws -> PendingSyncOperationRequest {
        PendingSyncOperationRequest(
            ownerUserID: identity.userID,
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 1, localCreatedAt: Date()),
            operationKind: .saveCountdown, idempotencyScope: "couple_dates",
            requestData: try JSONEncoder().encode(
                CustomCountdown(id: UUID(), title: title, targetDate: "2090-02-28")
            ),
            coupleID: couple
        )
    }
}

/// A server where the couple already has as many countdowns as they can have.
private struct FullCountdownsGateway: CoupleDatesGateway {
    func saveCountdown(_: CustomCountdown, operation _: SyncClientOperation) throws -> CustomCountdown? {
        throw PaeoniaConvexError.server(code: "23514", message: "a couple can have at most 50 countdowns")
    }

    func deleteCountdown(id _: UUID, operation _: SyncClientOperation) {}

    func setBirthday(_ payload: SetBirthdayPayload, operation _: SyncClientOperation) -> RemoteBirthdayResult {
        RemoteBirthdayResult(userID: payload.userID, birthday: payload.birthday)
    }
}
