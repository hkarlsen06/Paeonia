import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// The person took one of three photos out before their memory was sent. The server put the other two into
/// the partner's memory, and the phone never heard. Then they took out a second one. No request the phone
/// can still build is the one the server took, so the memory can't find out where its photos went.
struct MemoryRemovalAfterJoinTests {
    /// The person lost their key. The phone can't open the memory again, and the server never had it under
    /// that ID, so it waits. The removal doesn't have to.
    @Test(arguments: [1, 2])
    func aRemovedPhotoLeavesThePartnersMemoryAfterALostKey(count: Int) async throws {
        let phone = try await JoiningPhone()
        if count == 2 { try await phone.remove(phone.photos[0]) }
        try await phone.sendWithoutAnAnswer()
        try await phone.remove(phone.photos[1])
        try await phone.loseHistory()

        try await phone.drain(.manualRefresh)

        let left = count == 2 ? [phone.photos[2]] : [phone.photos[0], phone.photos[2]]
        #expect(await phone.server.visiblePhotos(of: phone.owner) == left)
        #expect(await phone.server.visiblePhotos(of: phone.partner) == [phone.partnerPhoto])
        let waiting = try #require(try await phone.queued(.createMemory).first)
        let words = try JSONDecoder().decode(CreateMemoryOperationPayload.self, from: waiting.requestData ?? Data())
        #expect(words.title == "Bergen")
        #expect(words.noteBody == "Rain")
    }

    /// The server takes the memory after the phone stopped waiting for an answer, and after the removal has
    /// asked for a photo that wasn't there yet.
    @Test @MainActor func aRemovalStaysInLineUntilTheMemoryHasItsAnswer() async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory(photos: 2)
        let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        let create = try #require(try await phone.queue.inFlightOperations(
            ownerUserID: phone.owner, kind: .createMemory
        ).first)
        await phone.server.refuse(URLError(.timedOut))
        try await phone.drain()
        try await phone.remove(photos[0], from: memoryID)
        await phone.server.refuse(nil)
        try await phone.drain()
        #expect(try await phone.queue.inFlightOperations(ownerUserID: phone.owner, kind: .removeMemoryMedia).count == 1)

        let sent = try JSONDecoder().decode(CreateMemoryOperationPayload.self, from: create.requestData ?? Data())
        _ = try await phone.server.createMemory(sent, operation: create.operation)
        try await phone.drain(.manualRefresh)

        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs == [photos[1]])
        #expect(try await phone.isIdle())
    }
}

/// The app's own store and memory handlers, with a server that puts a new memory into the partner's.
private struct JoiningPhone {
    let pair = EncryptionFixture.Pair()
    let waitingID = UUID()
    let joinedID = UUID()
    let partnerPhoto = UUID()
    let photos = [UUID(), UUID(), UUID()]
    let server: VisitJoinServer
    let queue: SwiftDataPendingSyncOperationRepository
    let records: SwiftDataMemoryRecordRepository
    let service: MemoryDataService
    private let container: ModelContainer
    private let encryption = PaeoniaEncryption(
        retries: ContentRetryStore(directory: .temporaryDirectory.appending(path: UUID().uuidString))
    )

    var owner: UUID { pair.alice.id }
    var partner: UUID { pair.bob.id }

    init(isCall: Bool = false) async throws {
        encryption.install(pair.session(for: pair.alice))
        container = try PaeoniaLocalStore(inMemory: true).container
        queue = SwiftDataPendingSyncOperationRepository(container: container)
        records = SwiftDataMemoryRecordRepository(container: container, mediaCache: nil)
        service = MemoryDataService(memoryStore: records, pendingOperationStore: queue, encryption: encryption)
        let visitID = UUID()
        server = VisitJoinServer(
            me: pair.alice.id, partner: pair.bob.id, coupleID: pair.couple, joinedID: joinedID, visitID: visitID
        )
        await server.useEncryptedJoin()
        await server.seedPartner(photo: partnerPhoto)
        let media = photos.enumerated().map { [pair] index, id in
            MemoryVisitJoinTests.photo(id: id, owner: pair.alice.id, sortOrder: index + 1)
        }
        try await asMe {
            _ = try await service.createMemory(
                ownerUserID: owner, coupleID: pair.couple, memoryID: waitingID, title: "Bergen",
                memoryDate: "2026-06-30", noteBody: isCall ? nil : "Rain", optimisticMedia: media,
                visitID: isCall ? nil : visitID, callID: isCall ? UUID() : nil, operation: Self.operation()
            )
        }
    }

    private static func operation() -> SyncClientOperation { SyncClientOperation(clientID: UUID(), clientSequence: 1) }

    private func asMe(_ work: () async throws -> Void) async throws {
        try await PaeoniaEncryption.$pendingIdentity.withValue(encryption.requireIdentity()) { try await work() }
    }

    func queued(_ kind: SyncPendingOperationKind) async throws -> [PendingSyncOperationSnapshot] {
        try await queue.inFlightOperations(ownerUserID: owner, kind: kind)
    }

    func memory(_ id: UUID) async throws -> MemoryRecord? {
        try await records.load(ownerUserID: owner, memoryID: id)
    }

    func remove(_ photo: UUID) async throws {
        try await asMe {
            _ = try await service.removeMemoryMedia(
                ownerUserID: owner, memoryID: waitingID, memoryMediaID: photo, operation: Self.operation()
            )
        }
    }

    /// The server takes the memory. The connection drops before the answer.
    func sendWithoutAnAnswer() async throws {
        await server.loseNextCreateAnswer()
        try await drain(.localChange)
    }

    func loseHistory() async throws {
        let context = ModelContext(container)
        try SwiftDataMemoryRecordRepository.redactHistory(owner: owner, couple: pair.couple, in: context)
        try context.save()
        MemoryRecordCache.shared.invalidate(container: container, ownerUserID: owner)
        #expect(try await memory(waitingID)?.snapshot.isUnavailable == true)
    }

    func drain(_ reason: SyncRequestReason) async throws {
        let create = CreateMemoryPendingOperationHandler(gateway: server, memoryStore: records, encryption: encryption)
        try await PendingSyncOperationDrainStream(
            handlers: [
                SealingCreateHandler(create: create, encryption: encryption),
                HideMemoryPendingOperationHandler(gateway: server, memoryStore: records),
                UpsertMemoryNotePendingOperationHandler(gateway: server, memoryStore: records),
                RemoveMemoryMediaPendingOperationHandler(gateway: server, memoryStore: records),
            ],
            access: PendingSyncAccess { [encryption] in try encryption.requireIdentity() },
            receiptLookup: { [server, joinedID, owner] _, kind, _ in
                #expect(kind == "create_memory")
                let isTaken = await server.photos.contains { $0.owner == owner }
                return OperationAcknowledgment(committed: isTaken, memoryID: isTaken ? joinedID : nil)
            },
            beginBackgroundTime: { {} }, reloadWidgets: { _ in }
        ).push(context: SyncContext(
            session: SyncSession(userID: owner, activeCoupleID: pair.couple), reason: reason,
            pendingOperationStore: queue, encryption: encryption
        ))
    }
}

/// Seals the title before the memory goes, as the app's connection to the server does. After a new key that
/// asks for the receipt of the earlier try.
private struct SealingCreateHandler: PendingSyncOperationHandling {
    let operationKind = SyncPendingOperationKind.createMemory
    let create: CreateMemoryPendingOperationHandler
    let encryption: PaeoniaEncryption

    func send(
        _ operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        let memory = try JSONDecoder().decode(CreateMemoryOperationPayload.self, from: operation.requestData ?? Data())
        _ = try encryption.sealText(memory.title, for: ContentBinding(
            "memory_title", object: memory.memoryID.encryptionID, revision: operation.operation.id.encryptionID
        ))
        return try await create.send(operation, context: context)
    }

    func reconcile(
        _ receipt: OperationAcknowledgment, for operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        try await create.reconcile(receipt, for: operation, context: context)
    }
}
