import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

struct MemoryHistoryCacheTests {
    let owner = UUID()
    let couple = UUID()
    let memory = UUID()

    func row(title: String?, id: UUID? = nil, coupleID: UUID? = nil) -> MemoryRemoteRow {
        .fixture(
            ownerUserID: owner, memoryID: id ?? memory, coupleID: coupleID ?? couple,
            title: title, syncUpdatedAt: Date(timeIntervalSince1970: 200)
        )
    }

    @Test func missingHistoryReplacesTheCachedSnapshotWithoutDiscardingTheOutbox() async throws {
        let local = try PaeoniaLocalStore(inMemory: true)
        let store = SwiftDataMemoryRecordRepository(container: local.container, mediaCache: nil)
        let pending = InMemoryPendingSyncOperationRepository()
        let service = MemoryDataService(memoryStore: store, pendingOperationStore: pending)
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let original = row(title: "Older title")
        try await store.saveRemote([original], ownerUserID: owner)
        let optimistic = try await service.updateMemory(
            ownerUserID: owner, memoryID: memory, expectedRevision: original.revision,
            title: "Draft", memoryDate: original.memoryDate, operation: operation
        )
        let before = try await pending.inFlightOperations(ownerUserID: owner, kind: .updateMemory)
        try await store.saveRemote([row(title: nil)], ownerUserID: owner)
        let reopened = SwiftDataMemoryRecordRepository(container: local.container, mediaCache: nil)
        let saved = try await reopened.load(ownerUserID: owner, memoryID: memory)
        #expect(saved?.snapshot.isUnavailable == true && saved?.snapshot.title == nil)
        #expect(saved?.pendingOperationID == operation.id && saved?.syncStatus == .dirty)
        await #expect(throws: ContentProtectionError.missingKey) { try await reopened.saveLocal(optimistic) }
        await #expect(throws: ContentProtectionError.missingKey) {
            try await service.hideMemory(
                ownerUserID: owner, memoryID: memory, expectedRevision: original.revision,
                operation: SyncClientOperation(clientID: UUID(), clientSequence: 2)
            )
        }
        let gateway = ScriptedMemoryGateway(rows: [original])
        let handler = UpdateMemoryPendingOperationHandler(gateway: gateway, memoryStore: reopened)
        let queued = try #require(before.first)
        let context = MemoryPendingOperationHandlerTests().context(pendingStore: pending)
        await #expect(throws: ContentProtectionError.missingKey) { try await handler.send(queued, context: context) }
        #expect(await gateway.updates.isEmpty)
        let after = try await pending.inFlightOperations(ownerUserID: owner, kind: .updateMemory)
        #expect(after.first?.requestData == queued.requestData)
        try await reopened.saveRemote([original], ownerUserID: owner)
        let restored = try await reopened.load(ownerUserID: owner, memoryID: memory)
        #expect(restored?.snapshot.title == original.title && restored?.pendingOperationID == operation.id)
    }

    @Test func conflictNeverRebasesAnOldTitleOverAMemoryThatCannotBeOpened() async throws {
        let fixture = MemoryPendingOperationHandlerTests()
        let server = MemoryRemoteRow.fixture(
            ownerUserID: fixture.ownerUserID, memoryID: fixture.memoryID, coupleID: fixture.coupleID,
            title: nil, revision: 5, syncUpdatedAt: Date()
        )
        let gateway = ScriptedMemoryGateway(
            rows: [server], updateFailures: [.server(code: "40001", message: "memory revision conflict")]
        )
        let handler = UpdateMemoryPendingOperationHandler(
            gateway: gateway, memoryStore: InMemoryMemoryRecordRepository()
        )
        let payload = UpdateMemoryOperationPayload(
            memoryID: fixture.memoryID, expectedRevision: 3, title: "Cached", memoryDate: "2026-07-02",
            baseTitle: "Cached", baseMemoryDate: "2026-06-30"
        )
        let operation = try fixture.snapshot(.updateMemory, payload)
        await #expect(throws: ContentProtectionError.missingKey) {
            try await handler.send(operation, context: fixture.context())
        }
        #expect(await gateway.updates.count == 1)
    }

    @Test func keyLossRedactsOnlyTheSelectedOwnerAndCoupleBeforeAnIncrementalRefresh() async throws {
        let local = try PaeoniaLocalStore(inMemory: true)
        let store = SwiftDataMemoryRecordRepository(container: local.container, mediaCache: nil)
        let other = UUID()
        let earlier = row(title: "Earlier", id: UUID(), coupleID: UUID())
        let original = row(title: "Title")
        try await store.saveRemote([earlier, original], ownerUserID: owner)
        try await store.saveRemote([original], ownerUserID: other)
        let service = MemoryDataService(
            memoryStore: store, pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        _ = try await service.upsertMemoryNote(
            ownerUserID: owner, memoryID: memory, expectedRevision: nil, body: "My draft", operation: operation
        )
        let context = ModelContext(local.container)
        try SwiftDataMemoryRecordRepository.redactHistory(owner: owner, couple: couple, in: context)
        try context.save()
        let saved = try await store.load(ownerUserID: owner, memoryID: memory)
        #expect(saved?.snapshot.isUnavailable == true && saved?.snapshot.ownNote == nil)
        #expect(saved?.pendingOperationID == operation.id)
        let untouched = try await store.load(ownerUserID: owner, memoryID: earlier.memoryID)
        #expect(untouched?.snapshot.title == earlier.title)
        try SwiftDataMemoryRecordRepository.redactHistory(owner: owner, couple: nil, in: context)
        try context.save()
        let all = try await store.load(ownerUserID: owner)
        #expect(all.count == 2 && all.allSatisfy(\.snapshot.isUnavailable))
        let otherRecord = try await store.load(ownerUserID: other, memoryID: memory)
        #expect(otherRecord?.snapshot.title == original.title)
    }
}

extension MemoryHistoryCacheTests {
    @Test @MainActor func staleCountdownAndVisitWritesCannotReplaceTheReadOnlyRows() throws {
        let day = "2027-01-01"
        let countdown = CustomCountdown(id: UUID(), title: "", targetDate: day, unreadable: true)
        let dates = CoupleDates(countdowns: [countdown])
        let stale = CustomCountdown(id: countdown.id, title: "Cached title", targetDate: day)
        #expect(dates.applying([.save(stale), .delete(stale.id)]) == dates)
        let event = CoupleDateEvent(kind: .countdown(countdown), date: Date(), daysRemaining: 0)
        #expect(CoupleDateEditor(event) == nil)
        #expect(!event.title(names: CoupleDateNames()).isEmpty)
        let visit = Visit(id: UUID(), startDate: day, endDate: day, unreadable: true)
        let item = TogetherListItem(id: UUID(), title: "", isDone: false, unreadable: true)
        let visits = CoupleVisits(visits: [visit], items: [item])
        var earlier = visit
        earlier.unreadable = nil
        earlier.place = MemoryPlace(name: "Private", latitude: 45, longitude: 12, city: nil, countryCode: nil)
        let save = SaveVisitPayload(earlier, server: nil, pending: [])
        let tick = SetTogetherItemDonePayload(id: item.id, title: "Private", isDone: true)
        let attempts: [VisitsWrite] = [
            .saveVisit(save), .deleteVisit(visit.id), .setItemDone(tick), .deleteItem(item.id)
        ]
        #expect(visits.applying(attempts) == visits)
        #expect(visits.confirming(.visit(earlier)) == visits)
        #expect(visits.confirming(.itemGone(item.id)) == visits)
        #expect(CoupleDateEditor(CoupleDateEvent(kind: .visit(visit), date: Date(), daysRemaining: 0)) == nil)
        let cached = try JSONEncoder().encode(visits)
        #expect(try JSONDecoder().decode(CoupleVisits.self, from: cached) == visits)
        let legacy = try JSONEncoder().encode(stale)
        #expect(try JSONDecoder().decode(CustomCountdown.self, from: legacy).unreadable == nil)
    }

    @Test func unavailableLookBackCannotOpenAnOlderCachedMemory() throws {
        let history = MemoryProtectionRecoveryTests.History()
        let preview: [String: Any] = [
            "kind": "memory", "on_this_day": false, "content_date": "2026-01-02",
            "memory": [
                "memory_id": history.object.encryptionID, "title_revision": history.revision.encryptionID,
                "title": try history.seal("memory_title"), "photo_media_asset_id": UUID().encryptionID
            ]
        ]
        let opened = try history.reveal("recap:get_recap_moments", [preview], as: [[String: Any]].self)
        let data = try JSONSerialization.data(withJSONObject: opened)
        let moments = try JSONDecoder().decode([LookBackItem].self, from: data)
        let item = try #require(moments.first)
        #expect(item.memory?.unreadable == true)
        #expect(item.memory?.photoMediaAssetID == nil && item.destination == nil)
    }
}

extension MemoryHistoryCacheTests {
    /// A signed row for another memory in the same couple must never become the base of this edit.
    @Test func targetedReadChecksItsRouteAndMemory() async throws {
        let pair = EncryptionFixture.Pair()
        let reader = PaeoniaEncryption.inMemory()
        var session = pair.session(for: pair.bob)
        session.hasReplacedKeys = true
        reader.install(session)
        let author = PaeoniaEncryption.inMemory()
        author.install(pair.session(for: pair.alice))
        let revision = UUID().encryptionID
        let source = MemoryRemoteRow.fixture(
            ownerUserID: pair.alice.id, memoryID: memory, coupleID: pair.couple, title: nil, syncUpdatedAt: Date()
        )
        let data = try PaeoniaConvexClient.encoder.encode(source)
        var wire = try #require(JSONSerialization.jsonObject(with: data) as? MemoryProtection.Row)
        wire["title"] = try author.sealText(
            "Weekend", for: ContentBinding("memory_title", object: memory.encryptionID, revision: revision)
        )
        wire["title_revision"] = revision
        wire["partner_note_body"] = try author.sealText(
            "By the sea", for: ContentBinding("memory_note", object: memory.encryptionID, revision: revision)
        )
        wire["partner_note_user_id"] = pair.alice.id.encryptionID
        wire["partner_note_body_revision"] = revision
        let gateway = try lookup(wire, reader: reader)
        let refresh = MemoryPendingOperationRefresh.self
        let opened = try await refresh.serverRow(memoryID: memory, gateway: gateway)
        #expect(opened?.title == "Weekend")
        #expect(opened?.partnerNoteBody == "By the sea")
        await #expect(throws: ContentProtectionError.wrongContext) {
            try await refresh.serverRow(memoryID: UUID(), gateway: gateway)
        }
        let placeholder = try lookup(MemoryLegacyReadTests.withheldMemory(wire), reader: reader)
        await #expect(throws: ContentProtectionError.missingKey) {
            try await refresh.serverRow(memoryID: memory, gateway: placeholder)
        }
        wire["title"] = "Plaintext"
        let invalid = try lookup(wire, reader: reader)
        await #expect(throws: ContentProtectionError.malformed) {
            try await refresh.serverRow(memoryID: memory, gateway: invalid)
        }
    }

    private func lookup(_ row: MemoryProtection.Row, reader: PaeoniaEncryption) throws -> LiveMemoryGateway {
        let host = "memory-\(UUID().encryptionID).test"
        let response = try JSONSerialization.data(withJSONObject: ["status": "success", "value": row])
        MediaStubURLProtocol.register(host: host) { request in
            let body = (try? JSONSerialization.jsonObject(with: request.body)) as? MemoryProtection.Row
            let args = body?["args"] as? MemoryProtection.Row
            let proof = args?["p_reader"] as? String
            #expect(body?["path"] as? String == "memories:get_memory")
            #expect(proof?.contains(".memories:get_memory.") == true)
            return response
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MediaStubURLProtocol.self]
        let client = PaeoniaConvexClient(
            deploymentURL: try #require(URL(string: "https://\(host)")),
            session: URLSession(configuration: configuration), encryption: reader, tokenProvider: { "token" }
        )
        return LiveMemoryGateway(client: client)
    }
}
