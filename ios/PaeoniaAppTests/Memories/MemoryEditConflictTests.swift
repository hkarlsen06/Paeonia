import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// Both partners change the same memory. Each phone seals a title for the operation that sends it, and
/// never another title for the same operation.
struct MemoryEditConflictTests {
    /// The partner's new title reaches the server while this phone, offline, still has the old one.
    @Test func aNewDateAndThePartnersNewTitleBothArrive() async throws {
        let phone = try await EditingPhone()
        try await phone.edit(title: "Lake", date: "2026-07-01")
        await phone.server.partnerEdits(title: "Our lake")

        try await phone.drain()

        try await phone.expectBothSides(title: "Our lake", date: "2026-07-01")
        #expect(await phone.server.takenFromPhone == 1)
        #expect(phone.sealedCopies.isEmpty)
    }

    /// The server took the edit, and the phone never heard. The partner then changed the memory again. The
    /// repeated edit must not put back the title or the date it had.
    @Test func aRepeatedEditUndoesNothingThePartnerDidAfterIt() async throws {
        let phone = try await EditingPhone()
        try await phone.edit(title: "Lake", date: "2026-07-01")
        await phone.server.partnerEdits(title: "Our lake")
        await phone.server.loseNextAnswer()
        try await phone.drain()
        #expect(await phone.server.takenFromPhone == 1)
        await phone.server.partnerEdits(title: "The cold lake", date: "2026-07-02")

        try await phone.drain(.manualRefresh)

        try await phone.expectBothSides(title: "The cold lake", date: "2026-07-02")
        #expect(await phone.server.takenFromPhone == 1)
    }

    /// The edit already carries the partner's first title when the partner changes it again.
    @Test func thePartnersNextTitleSurvivesToo() async throws {
        let phone = try await EditingPhone()
        try await phone.edit(title: "Lake", date: "2026-07-01")
        await phone.server.partnerEdits(title: "Our lake")
        await phone.server.partnerEditsAfterNextRead(title: "Our cold lake")

        try await phone.drain()

        try await phone.expectBothSides(title: "Our cold lake", date: "2026-07-01")
        #expect(await phone.server.takenFromPhone == 1)
    }

    /// Only the words about a photo changed, so they are all the edit has left to send once it takes the
    /// partner's title.
    @Test func aNewPhotoDescriptionAndThePartnersNewTitleBothArrive() async throws {
        let phone = try await EditingPhone()
        try await phone.edit(title: "Lake", date: "2026-06-30", description: "Two people by a lake")
        await phone.server.partnerEdits(title: "Our lake")

        try await phone.drain()

        try await phone.expectBothSides(title: "Our lake", date: "2026-06-30", description: "Two people by a lake")
        #expect(await phone.server.takenFromPhone == 1)
        #expect(phone.sealedCopies.isEmpty)
    }

    /// Both changed the title, and the one who saves last wins, as before. The partner's date stays.
    @Test func theirOwnNewTitleStillWinsOverThePartners() async throws {
        let phone = try await EditingPhone()
        try await phone.edit(title: "Cold lake", date: "2026-06-30")
        await phone.server.partnerEdits(title: "Our lake", date: "2026-07-02")

        try await phone.drain()

        try await phone.expectBothSides(title: "Cold lake", date: "2026-07-02")
        #expect(await phone.server.takenFromPhone == 1)
    }

    /// The server took the edit under this ID, but with other bytes. That the memory no longer has the photo
    /// the edit describes is no reason to send the rest of it once more.
    @Test func anEditTheServerTookIsNotSentAgainWithoutARemovedPhoto() async throws {
        let (owner, memoryID) = (UUID(), UUID())
        let gateway = ScriptedMemoryGateway(
            rows: [.fixture(
                ownerUserID: owner, memoryID: memoryID, coupleID: UUID(), title: "Our lake",
                memoryDate: "2026-07-02", revision: 5, syncUpdatedAt: Date()
            )],
            updateFailures: [.server(code: "23505", message: "client operation replay hash mismatch")]
        )
        let queue = InMemoryPendingSyncOperationRepository()
        try await queue.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: SyncClientOperation(clientID: UUID(), clientSequence: 1),
            operationKind: .updateMemory, idempotencyScope: "memory",
            requestData: JSONEncoder().encode(UpdateMemoryOperationPayload(
                memoryID: memoryID, expectedRevision: 1, title: "Lake", memoryDate: "2026-07-01", baseTitle: "Lake",
                baseMemoryDate: "2026-06-30",
                photoDescriptions: [MemoryPhotoDescription(mediaAssetID: UUID(), text: "Two people by a lake")]
            ))
        ))

        try await PendingSyncOperationDrainStream(
            handlers: [
                UpdateMemoryPendingOperationHandler(gateway: gateway, memoryStore: InMemoryMemoryRecordRepository()),
            ],
            beginBackgroundTime: { {} }, reloadWidgets: { _ in }
        ).push(context: SyncContext(
            session: SyncSession(userID: owner), reason: .localChange, pendingOperationStore: queue
        ))

        #expect(await gateway.updates.count == 1)
        #expect(try await queue.inFlightOperations(ownerUserID: owner, kind: .updateMemory).isEmpty)
    }

    /// 1.0.2 and 1.1 tried such an edit again and again, and held back what the person changed after it.
    @Test func anEditThatAnOlderVersionLeftStuckGetsGoing() async throws {
        let phone = try await EditingPhone()
        let stuck = SyncClientOperation(
            clientID: UUID(), clientSequence: 1, localCreatedAt: Date(timeIntervalSinceNow: -5 * 86_400)
        )
        await phone.server.partnerEdits(title: "Our lake")
        try await phone.leaveStuck(stuck, title: "Lake", date: "2026-07-01")
        try await phone.edit(title: "Lake", date: "2026-07-03")

        try await phone.drain(.manualRefresh)
        // The later edit waits a few seconds for the stuck one, and then goes in a run of its own.
        try await phone.drain(.manualRefresh)

        try await phone.expectBothSides(title: "Our lake", date: "2026-07-03")
        #expect(phone.sealedCopies.isEmpty)

        await phone.server.partnerEdits(title: "The cold lake")
        try await phone.receiveFeed()
        #expect(try await phone.local().snapshot.title == "The cold lake")
    }
}

/// The app's own store, queue, handler and encryption, with one memory both partners can change.
private struct EditingPhone {
    let owner: UUID
    let memoryID = UUID()
    let server: SealedMemoryServer
    let queue: SwiftDataPendingSyncOperationRepository
    private let records: SwiftDataMemoryRecordRepository
    private let service: MemoryDataService
    private let encryption: PaeoniaEncryption
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    init() async throws {
        let container = try PaeoniaLocalStore(inMemory: true).container
        let pair = EncryptionFixture.Pair()
        owner = pair.alice.id
        encryption = PaeoniaEncryption(retries: ContentRetryStore(directory: folder))
        encryption.install(pair.session(for: pair.alice))
        server = SealedMemoryServer(
            owner: owner, couple: pair.couple, memoryID: memoryID, encryption: encryption
        )
        queue = SwiftDataPendingSyncOperationRepository(container: container)
        records = SwiftDataMemoryRecordRepository(container: container, mediaCache: nil)
        service = MemoryDataService(memoryStore: records, pendingOperationStore: queue, encryption: encryption)
        try await receiveFeed()
    }

    var sealedCopies: [URL] {
        let mine = folder.appending(path: owner.encryptionID)
        return (try? FileManager.default.contentsOfDirectory(at: mine, includingPropertiesForKeys: nil)) ?? []
    }

    func local() async throws -> MemoryRecord {
        try #require(await records.load(ownerUserID: owner, memoryID: memoryID))
    }

    func edit(title: String, date: String, description: String? = nil) async throws {
        let described = description.map { MemoryPhotoDescription(mediaAssetID: server.photoID, text: $0) }
        _ = try await service.updateMemory(
            ownerUserID: owner, memoryID: memoryID, expectedRevision: local().snapshot.revision, title: title,
            memoryDate: date, photoDescriptions: described.map { [$0] } ?? [],
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 2)
        )
    }

    /// What the live feed does with the server's copy.
    func receiveFeed() async throws {
        let row = try #require(await server.loadMemory(id: memoryID))
        try await records.saveRemote([row], ownerUserID: owner, mergePolicy: .preserveLocalChanges)
    }

    func drain(_ reason: SyncRequestReason = .localChange) async throws {
        try await PendingSyncOperationDrainStream(
            handlers: [UpdateMemoryPendingOperationHandler(gateway: server, memoryStore: records)],
            beginBackgroundTime: { {} }, reloadWidgets: { _ in }
        ).push(context: SyncContext(
            session: SyncSession(userID: owner), reason: reason, pendingOperationStore: queue, encryption: encryption
        ))
    }

    /// The edit as 1.0.2 and 1.1 left it: their queued JSON, the memory as they showed it, the title sealed at
    /// the first try, and the tries that failed on this phone.
    func leaveStuck(_ operation: SyncClientOperation, title: String, date: String) async throws {
        let before = try await local().snapshot
        _ = try await MemoryDataService(
            memoryStore: records, pendingOperationStore: InMemoryPendingSyncOperationRepository(),
            encryption: encryption
        ).updateMemory(
            ownerUserID: owner, memoryID: memoryID, expectedRevision: before.revision, title: title,
            memoryDate: date, operation: operation
        )
        let json = """
        {"title":"\(title)","memoryDate":"\(date)","baseTitle":"\(try #require(before.title))",\
        "photoDescriptions":[],"memoryID":"\(memoryID.uuidString)","expectedRevision":\(before.revision),\
        "baseMemoryDate":"\(before.memoryDate)"}
        """
        try await queue.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: operation, operationKind: .updateMemory,
            idempotencyScope: "memory:\(memoryID.uuidString.lowercased())", requestData: Data(json.utf8)
        ))
        let edit = try JSONDecoder().decode(UpdateMemoryOperationPayload.self, from: Data(json.utf8))
        await #expect(throws: SealedMemoryServer.conflict) {
            try await server.updateMemory(edit, operation: operation)
        }
        for _ in 0 ..< 3 {
            try await queue.markSending(clientOperationID: operation.id, at: Date())
            try await queue.markRetryableFailure(
                clientOperationID: operation.id,
                failure: PendingSyncFailure(ContentProtectionError.conflictingRevision),
                nextRetryAt: Date(timeIntervalSinceNow: 3_600), at: Date()
            )
        }
    }

    func expectBothSides(
        title: String, date: String, description: String = "A lake",
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let left = try await queue.operationsForMediaRetention(ownerUserID: owner, kind: .updateMemory) ?? []
        #expect(left.map(\.lastError) == [], "Nothing may be left in the queue", sourceLocation: sourceLocation)
        let failedSeals = await server.failedSeals
        #expect(failedSeals == [], sourceLocation: sourceLocation)
        let theirs = await server.memory
        #expect([theirs.title, theirs.date] == [title, date], sourceLocation: sourceLocation)
        let theirDescription = await server.photoDescription
        #expect(theirDescription == description, sourceLocation: sourceLocation)
        let mine = try await local()
        #expect([mine.snapshot.title, mine.snapshot.memoryDate] == [title, date], sourceLocation: sourceLocation)
        #expect(mine.snapshot.media.map(\.accessibilityText) == [description], sourceLocation: sourceLocation)
        #expect(mine.syncStatus == .clean, sourceLocation: sourceLocation)
    }
}

/// `update_memory`: a write it already took is answered from its ID before anything else is checked, the same
/// ID with other sealed bytes is refused, and then the revision must match.
private actor SealedMemoryServer: MemoryGateway {
    static let conflict = PaeoniaConvexError.server(code: "40001", message: "memory revision conflict")

    /// The person's own photo in the memory.
    let photoID = UUID()
    private(set) var photoDescription = "A lake"
    private let owner: UUID
    private let couple: UUID
    private let memoryID: UUID
    private let encryption: PaeoniaEncryption
    private(set) var memory = (title: "Lake", date: "2026-06-30", revision: 1)
    /// What this phone refused to seal, such as another title for the same operation.
    private(set) var failedSeals: [String] = []
    private var taken: [UUID: Data] = [:]
    private var losesAnswer = false
    private var titleAfterNextRead: String?

    init(owner: UUID, couple: UUID, memoryID: UUID, encryption: PaeoniaEncryption) {
        self.owner = owner
        self.couple = couple
        self.memoryID = memoryID
        self.encryption = encryption
    }

    var takenFromPhone: Int { taken.count }

    func partnerEdits(title: String, date: String? = nil) {
        memory = (title, date ?? memory.date, memory.revision + 1)
    }

    /// The partner changes the title again between the phone's next read and its next try.
    func partnerEditsAfterNextRead(title: String) { titleAfterNextRead = title }

    /// Takes the next edit, and the phone never hears about it.
    func loseNextAnswer() { losesAnswer = true }

    func loadMemory(id: UUID) -> MemoryRemoteRow? {
        defer {
            if let title = titleAfterNextRead {
                titleAfterNextRead = nil
                partnerEdits(title: title)
            }
        }
        let changed = Date(timeIntervalSince1970: TimeInterval(memory.revision * 100))
        let photo = MemoryMediaStateRow(
            memoryMediaID: photoID, mediaAssetID: photoID, ownerUserID: owner, sortOrder: 0, deletedAt: nil,
            moderationStatus: .visible, assetDeletedAt: nil, assetModerationStatus: .visible,
            assetStorageDeleteStatus: "none", mediaType: .image, durationMs: nil, motionAssetID: nil,
            accessibilityText: photoDescription, updatedAt: changed
        )
        return .fixture(
            ownerUserID: owner, memoryID: id, coupleID: couple, title: memory.title, memoryDate: memory.date,
            revision: memory.revision, memoryMediaIDs: [photoID], memoryMediaStates: [photo], syncUpdatedAt: changed
        )
    }

    func updateMemory(
        _ payload: UpdateMemoryOperationPayload, operation: SyncClientOperation
    ) throws -> MemoryRevisionResponse? {
        let sent = try JSONEncoder().encode(UpdateMemoryRequest(payload: payload, operation: operation))
        var arguments = try #require(JSONSerialization.jsonObject(with: sent) as? [String: Any])
        do {
            try MemoryProtection.protect(
                path: "memories:update_memory", arguments: &arguments, encryption: encryption
            )
        } catch {
            failedSeals.append("\(error)")
            throw error
        }
        let request = try JSONSerialization.data(withJSONObject: arguments, options: .sortedKeys)
        if let earlier = taken[operation.id] {
            guard earlier == request else {
                throw PaeoniaConvexError.server(code: "23505", message: "client operation replay hash mismatch")
            }
            return nil
        }
        guard payload.expectedRevision == memory.revision else { throw Self.conflict }
        taken[operation.id] = request
        memory = (payload.title, payload.memoryDate, memory.revision + 1)
        for description in payload.photoDescriptions {
            #expect(description.mediaAssetID == photoID)
            photoDescription = description.text
        }
        if losesAnswer {
            losesAnswer = false
            throw URLError(.networkConnectionLost)
        }
        return nil
    }

    private struct Unused: Error {}

    func createMemory(_: CreateMemoryOperationPayload, operation _: SyncClientOperation) throws -> UUID {
        throw Unused()
    }

    func useUp(_: SyncClientOperation) throws { throw Unused() }

    func setMemoryPlace(
        _: SetMemoryPlaceOperationPayload, operation _: SyncClientOperation
    ) throws -> MemoryRevisionResponse? { throw Unused() }

    func hideMemory(
        _: HideMemoryOperationPayload, operation _: SyncClientOperation
    ) throws -> MemoryRevisionResponse? { throw Unused() }

    func upsertMemoryNote(
        _: UpsertMemoryNoteOperationPayload, operation _: SyncClientOperation
    ) throws -> MemoryNoteRevisionResponse? { throw Unused() }

    func deleteMemoryNote(_: DeleteMemoryNoteOperationPayload, operation _: SyncClientOperation) throws {
        throw Unused()
    }

    func attachMemoryMedia(
        _: AttachMemoryMediaOperationPayload, operation _: SyncClientOperation
    ) throws -> [UUID] { throw Unused() }

    func removeMemoryMedia(
        _: RemoveMemoryMediaOperationPayload, operation _: SyncClientOperation
    ) throws -> UUID { throw Unused() }
}
