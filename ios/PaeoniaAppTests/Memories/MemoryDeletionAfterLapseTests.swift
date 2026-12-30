import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// A memory, a photo or a note that the person deleted as the subscription ended. The partner has it until the
/// deletion reaches the server, however long the break was, and the person must never see it again.
@MainActor
struct MemoryDeletionAfterLapseTests {
    enum Thing: CaseIterable { case memory, photo, note }

    enum Break: CaseIterable {
        case fiveDays, fortyDays
        /// Up to 1.1 the phone gave up on a deletion that it had tried and that was more than 29 days old.
        case givenUpByAnEarlierVersion

        var days: Int { self == .fiveDays ? 5 : 40 }
    }

    enum FirstTry: CaseIterable { case none, inVain, thatArrived }

    @Test(arguments: Thing.allCases, Break.allCases)
    func aDeletionGoesWhenTheSubscriptionIsBack(thing: Thing, length: Break) async throws {
        for firstTry in FirstTry.allCases where length != .givenUpByAnEarlierVersion || firstTry != .none {
            let comment = Comment(rawValue: "\(firstTry)")
            let phone = try await DeletingPhone()
            let memoryID = try await phone.sharedMemory()
            let deleted = try await phone.delete(thing, of: memoryID)
            try await phone.first(firstTry)
            #expect(try await phone.shows(deleted) == false, comment)

            try await phone.pass(days: length.days)
            if length == .givenUpByAnEarlierVersion { try phone.giveUpDeletions() }
            try await phone.start()
            #expect(try await phone.shows(deleted) == false, comment)
            try await phone.drain()

            #expect(await !phone.server.has(deleted), comment)
            #expect(try await phone.shows(deleted) == false, comment)
            #expect(try await phone.isIdle(), comment)
        }
    }

    /// The server lets a person take back what is theirs without a subscription. If it refuses all the same, the
    /// deletion waits.
    @Test(arguments: Thing.allCases)
    func aDeletionRefusedWithoutASubscriptionWaitsForIt(thing: Thing) async throws {
        let phone = try await DeletingPhone()
        let deleted = try await phone.delete(thing, of: phone.sharedMemory())
        await phone.server.pay(false)
        for _ in 0 ..< 5 { try await phone.drain() }
        #expect(await phone.server.has(deleted))
        #expect(try await phone.isIdle() == false)

        try await phone.pass(days: 40)
        await phone.server.pay(true)
        try await phone.start()
        #expect(try await phone.shows(deleted) == false)
        try await phone.drain()
        #expect(await !phone.server.has(deleted))
        #expect(try await phone.isIdle())
    }

    /// Another device deleted the memory in the meantime.
    @Test(arguments: Thing.allCases)
    func aDeletionInAMemoryThatIsGoneEnds(thing: Thing) async throws {
        let phone = try await DeletingPhone()
        let memoryID = try await phone.sharedMemory()
        _ = try await phone.delete(thing, of: memoryID)
        try await phone.first(.inVain)
        await phone.server.change(memoryID) { $0.isDeleted = true }
        try await phone.pass(days: 40)
        try await phone.start()
        try await phone.drain()
        #expect(phone.model.record(for: memoryID) == nil)
        #expect(try await phone.isIdle())
    }
}

/// The server never got the memory, so there is nothing to delete, and nothing of it may go there later.
extension MemoryDeletionAfterLapseTests {
    enum NeverSent: CaseIterable {
        case triedInVain
        /// The person took it out of the queue under "Unconfirmed changes".
        case takenOutOfTheQueue
    }

    @Test(arguments: NeverSent.allCases)
    func theDeletionOfAMemoryThatNeverArrivedEnds(how: NeverSent) async throws {
        let phone = try await DeletingPhone()
        let memoryID = try await phone.phone.saveMemory(photos: 2)
        #expect(await phone.phone.addPhoto(to: memoryID))
        #expect(await phone.phone.edit(memoryID, title: "Loch", date: "2026-07-01"))
        try await phone.first(.inVain)
        if how == .takenOutOfTheQueue { try phone.takeOutOfQueue(.createMemory) }
        let deleted = try await phone.delete(.memory, of: memoryID)
        try await phone.first(.inVain)

        try await phone.pass(days: 40)
        for _ in 0 ..< 2 {
            try await phone.start()
            #expect(try await phone.shows(deleted) == false)
            try await phone.drain()
        }

        #expect(await phone.server.memories.isEmpty)
        #expect(await phone.server.everShown.isEmpty)
        #expect(try await phone.records.load(ownerUserID: phone.owner, memoryID: memoryID) == nil)
        #expect(try await phone.isIdle())
        #expect(phone.phone.sealedCopies.isEmpty)
        let asked = await phone.server.deletions
        try await phone.drain()
        #expect(await phone.server.deletions == asked)
    }

    enum Joined: CaseIterable { case stillThere, deletedByThePartner }

    /// The server put the photos into the partner's memory of the same visit, and the phone never heard.
    @Test(arguments: Joined.allCases)
    func theDeletionTakesThePhotosOutOfThePartnersMemory(joined: Joined) async throws {
        let phone = try await DeletingPhone()
        let (visitID, partnersPhoto) = (UUID(), UUID())
        let partners = await phone.server.addPartnersMemory(of: visitID, photo: partnersPhoto)
        let memoryID = try await phone.phone.saveMemory(photos: 2, of: visitID)
        try await phone.first(.thatArrived)
        #expect(await phone.server.memories[partners]?.photos.count == 3)
        let deleted = try await phone.delete(.memory, of: memoryID)
        try await phone.first(.inVain)
        if joined == .deletedByThePartner { await phone.server.change(partners) { $0.isDeleted = true } }

        try await phone.pass(days: 40)
        try await phone.start()
        for _ in 0 ..< 2 { try await phone.drain() }

        if joined == .stillThere {
            #expect(await phone.server.memories[partners]?.photos == [partnersPhoto: partnersPhoto])
            #expect(await phone.server.memories[partners]?.isDeleted == false)
        }
        #expect(await phone.server.memories.count == 1)
        #expect(try await phone.shows(deleted) == false)
        #expect(try await phone.isIdle())
    }

    /// The server fails at the first photo that the deletion takes back. Nothing else remembers the photos, so the
    /// deletion has to stay.
    @Test(arguments: [true, false])
    func aServerErrorDoesNotEndTheDeletion(isJoined: Bool) async throws {
        let phone = try await DeletingPhone()
        let (visitID, partnersPhoto) = (UUID(), UUID())
        let partners = await phone.server.addPartnersMemory(of: visitID, photo: partnersPhoto)
        let memoryID = try await phone.phone.saveMemory(photos: 2, of: isJoined ? visitID : UUID())
        try await phone.first(.thatArrived)
        let deleted = try await phone.delete(.memory, of: memoryID)
        try await phone.first(.inVain)
        try await phone.pass(days: 40)
        try await phone.start()

        await phone.server.crashAtNextPhoto()
        try await phone.drain()
        #expect(try await phone.queued(.hideMemory).count == 1)
        #expect(try await phone.shows(deleted) == false)

        try await phone.drain()
        #expect(await phone.server.memories[partners]?.photos == [partnersPhoto: partnersPhoto])
        #expect(await !phone.server.has(deleted))
        #expect(try await phone.shows(deleted) == false)
        #expect(try await phone.isIdle())
    }

    /// The person took the memory out of the queue under "Unconfirmed changes", and still has it on the phone. Then
    /// they removed a photo, which the server never got, or put into the partner's memory of the same visit.
    @Test(arguments: [nil, .stillThere, .deletedByThePartner] as [Joined?])
    func theRemovalOfAPhotoInAMemoryThatIsOnlyHereEnds(joined: Joined?) async throws {
        let phone = try await DeletingPhone()
        let (visitID, partnersPhoto) = (UUID(), UUID())
        let partners = await phone.server.addPartnersMemory(of: visitID, photo: partnersPhoto)
        let memoryID = try await phone.phone.saveMemory(photos: 2, of: visitID)
        try await phone.first(joined == nil ? .inVain : .thatArrived)
        try phone.takeOutOfQueue(.createMemory)
        let deleted = try await phone.delete(.photo, of: memoryID)
        try await phone.first(.inVain)
        if joined == .deletedByThePartner { await phone.server.change(partners) { $0.isDeleted = true } }

        try await phone.pass(days: 40)
        try await phone.start()
        try await phone.drain()
        #expect(try await phone.isIdle())
        #expect(await !phone.server.has(deleted))
        #expect(try await phone.shows(deleted) == false)
        #expect(phone.model.record(for: memoryID) != nil)
    }

    /// A photo that the person added stopped after 29 days, and then they deleted the memory. It must not stay in
    /// the list of changes that nobody could confirm.
    @Test func nothingOfADeletedMemoryIsLeftToConfirm() async throws {
        let phone = try await DeletingPhone()
        let memoryID = try await phone.sharedMemory()
        #expect(await phone.phone.addPhoto(to: memoryID))
        #expect(await phone.phone.edit(memoryID, title: "Loch", date: "2026-07-01"))
        try await phone.first(.inVain)
        let deleted = try await phone.delete(.memory, of: memoryID)
        try await phone.pass(days: 40)
        try await phone.start()
        for _ in 0 ..< 2 { try await phone.drain() }
        #expect(await !phone.server.has(deleted))
        #expect(try await phone.isIdle())
        #expect(phone.phone.sealedCopies.isEmpty)
    }
}

/// A note is gone from the server when it is deleted, and the next one starts at the first revision again.
extension MemoryDeletionAfterLapseTests {
    @Test(arguments: FirstTry.allCases)
    func aNoteWrittenAfterTheDeletionStays(firstTry: FirstTry) async throws {
        let phone = try await DeletingPhone()
        let memoryID = try await phone.sharedMemory()
        _ = try await phone.delete(.note, of: memoryID)
        try await phone.first(firstTry)
        try await phone.pass(days: 20)
        // On the person's iPad, which had seen the deletion or made its own.
        await phone.server.change(memoryID) { $0.note = .init(body: "Back again") }
        try await phone.pass(days: 20)
        try await phone.start()
        try await phone.drain()

        // A deletion that was never tried is one that the person made just now, as far as the server knows.
        if firstTry != .none {
            #expect(await phone.server.memories[memoryID]?.note?.body == "Back again")
            #expect(phone.model.record(for: memoryID)?.snapshot.ownNote?.visibleBody == "Back again")
        }
        #expect(try await phone.isIdle())
    }

    enum LateNote: CaseIterable {
        case stillWaiting
        /// The answer was lost, and then it was too late to ask for it.
        case arrivedWithoutAnAnswer
    }

    /// The server put the memory into the partner's one of the same visit. The person deletes their part of it while
    /// the note that they wrote still waits for its next try.
    @Test(arguments: LateNote.allCases)
    func theNoteOfAJoinedMemoryDoesNotOutliveItsDeletion(note: LateNote) async throws {
        let phone = try await DeletingPhone()
        let (visitID, partnersPhoto) = (UUID(), UUID())
        let partners = await phone.server.addPartnersMemory(of: visitID, photo: partnersPhoto)
        let memoryID = try await phone.phone.saveMemory(photos: 1, of: visitID)
        let waiting = try #require(phone.model.record(for: memoryID))
        await phone.server.takeNotes(false)
        for _ in 0 ..< 2 { try await phone.drain() }
        #expect(await phone.server.memories[partners]?.photos.count == 2)
        #expect(try await phone.queued(.upsertMemoryNote).count == 1)
        await phone.server.takeNotes(true)

        await phone.model.deleteMemory(waiting)
        #expect(try await phone.queued(.deleteMemoryNote).count == 1)
        switch note {
        case .stillWaiting:
            try await phone.drain(.localChange)
        case .arrivedWithoutAnAnswer:
            try await phone.first(.inVain)
            try await phone.first(.thatArrived)
            #expect(await phone.server.memories[partners]?.note != nil)
            try await phone.pass(days: 40)
            try await phone.start()
        }
        for _ in 0 ..< 2 { try await phone.drain() }

        #expect(await phone.server.memories[partners]?.photos == [partnersPhoto: partnersPhoto])
        #expect(await phone.server.memories[partners]?.note == nil)
        #expect(phone.model.record(for: partners)?.snapshot.ownNote?.visibleBody == nil)
        #expect(try await phone.isIdle())
    }
}

/// The phone can't open the memory for a while, such as before a new key is approved.
extension MemoryDeletionAfterLapseTests {
    @Test func aDeletedMemoryStaysHiddenWithoutItsKey() async throws {
        let phone = try await DeletingPhone()
        let memoryID = try await phone.sharedMemory()
        let deleted = try await phone.delete(.memory, of: memoryID)
        // Nothing is read from the disk yet, as after a launch.
        MemoryRecordCache.shared.invalidate(container: phone.phone.container, ownerUserID: phone.owner)
        try await phone.records.saveRemote(
            [.fixture(
                ownerUserID: phone.owner, memoryID: memoryID, coupleID: phone.phone.couple, title: nil,
                syncUpdatedAt: Date()
            )],
            ownerUserID: phone.owner, mergePolicy: .preserveLocalChanges
        )
        await phone.model.load()
        #expect(try await phone.shows(deleted) == false)
        try await phone.start()
        #expect(try await phone.shows(deleted) == false)
        try await phone.drain()
        #expect(await !phone.server.has(deleted))
        #expect(try await phone.isIdle())
    }
}

/// `RefusalPhone` with a server that keeps notes, visits and receipts.
@MainActor
struct DeletingPhone {
    /// What the person deleted, by the ID that the server and the phone know it by.
    enum Deleted {
        case memory(UUID)
        case photo(UUID, of: UUID)
        case note(of: UUID)
    }

    let phone: RefusalPhone
    let server: MemoryKeepingServer
    private let keys = EncryptionAccessState.HistoryAccess(archive: UUID(), revision: UUID())

    var owner: UUID { phone.owner }
    var model: MemoriesViewModel { phone.model }
    var records: SwiftDataMemoryRecordRepository { phone.records }

    init() async throws {
        phone = try await RefusalPhone()
        server = MemoryKeepingServer(owner: phone.owner, couple: phone.couple)
        // A deletion names no couple, so the queue takes it from what the phone last heard.
        let context = ModelContext(phone.container)
        context.insert(LocalAccessSyncSnapshot(
            ownerUserID: phone.owner, relationshipStateData: try JSONSerialization.data(withJSONObject: [
                "couple_id": phone.couple.uuidString, "relationship_status": "active", "member_status": "active",
                "accepted_invite": false
            ])
        ))
        try context.save()
        try await phone.open(keys)
    }

    /// Two photos and a note that both partners have.
    func sharedMemory() async throws -> UUID {
        let memoryID = try await phone.saveMemory(photos: 2)
        try await drain()
        try #require(try await isIdle())
        #expect(model.record(for: memoryID)?.snapshot.ownNote?.visibleBody == "Cold water")
        return memoryID
    }

    func delete(_ thing: MemoryDeletionAfterLapseTests.Thing, of memoryID: UUID) async throws -> Deleted {
        let record = try #require(model.record(for: memoryID))
        defer { PendingSyncOperationCache.shared.invalidate(container: phone.container, ownerUserID: owner) }
        switch thing {
        case .memory:
            await model.deleteMemory(record)
            return .memory(memoryID)
        case .photo:
            let photo = try #require(record.snapshot.visibleMemoryMediaIDs.first)
            try await phone.remove(photo, from: memoryID)
            await model.load()
            return .photo(photo, of: memoryID)
        case .note:
            _ = try await phone.service.deleteOwnNote(ownerUserID: owner, memoryID: memoryID, operation: operation())
            await model.load()
            return .note(of: memoryID)
        }
    }

    private func operation() -> SyncClientOperation { SyncClientOperation(clientID: UUID(), clientSequence: 50) }

    func first(_ firstTry: MemoryDeletionAfterLapseTests.FirstTry) async throws {
        switch firstTry {
        case .none: return
        // Not a lost connection, which ends the run at the first write.
        case .inVain: await server.fail(URLError(.badServerResponse))
        case .thatArrived: await server.loseAnswers(true)
        }
        try await drain()
        await server.fail(nil)
        await server.loseAnswers(false)
        let left = try ModelContext(phone.container).fetch(FetchDescriptor<LocalPendingSyncOperation>())
        #expect(left.contains { $0.status == .failedRetryable && $0.attemptCount > 0 }, "nothing was tried")
    }

    /// The paywall hides the relationship for this long.
    func pass(days: Int) async throws {
        try await phone.lapse()
        try phone.changeQueue { $0.localCreatedAt.addTimeInterval(-Double(days) * 86_400) }
        await server.pass(days: days)
    }

    func giveUpDeletions() throws {
        try phone.changeQueue { $0.status = .unconfirmed }
    }

    func takeOutOfQueue(_ kind: SyncPendingOperationKind) throws {
        let context = ModelContext(phone.container)
        for write in try context.fetch(FetchDescriptor<LocalPendingSyncOperation>()) where write.operationKind == kind {
            context.delete(write)
        }
        try context.save()
        PendingSyncOperationCache.shared.invalidate(container: phone.container, ownerUserID: owner)
    }

    /// The app opens with the subscription back, and the server sends the memories again before anything goes up.
    func start() async throws {
        MemoryRecordCache.shared.invalidate(container: phone.container, ownerUserID: owner)
        PendingSyncOperationCache.shared.invalidate(container: phone.container, ownerUserID: owner)
        try await phone.open(keys)
        try await records.saveRemote(server.rows, ownerUserID: owner, mergePolicy: .preserveLocalChanges)
        await model.load()
    }

    func drain(_ reason: SyncRequestReason = .manualRefresh, isOffline: Bool = false) async throws {
        let (images, encryption) = (phone.images, phone.encryption)
        try await PendingSyncOperationDrainStream(
            handlers: [
                CreateMemoryPendingOperationHandler(
                    gateway: server, memoryStore: records, uploader: server, imageCache: images, encryption: encryption
                ),
                UpdateMemoryPendingOperationHandler(gateway: server, memoryStore: records),
                SetMemoryPlacePendingOperationHandler(gateway: server, memoryStore: records),
                HideMemoryPendingOperationHandler(gateway: server, memoryStore: records),
                UpsertMemoryNotePendingOperationHandler(gateway: server, memoryStore: records),
                DeleteMemoryNotePendingOperationHandler(gateway: server, memoryStore: records),
                AttachMemoryMediaPendingOperationHandler(
                    gateway: server, memoryStore: records, uploader: server, imageCache: images, encryption: encryption
                ),
                RemoveMemoryMediaPendingOperationHandler(gateway: server, memoryStore: records),
                CreateChatThreadOperationHandler(
                    gateway: phone.chat, cache: FileThreadChatCache(directoryURL: phone.folder)
                ),
                SendChatMessageOperationHandler(
                    gateway: phone.chat, cache: FileThreadChatCache(directoryURL: phone.folder)
                ),
            ],
            access: PendingSyncAccess { try encryption.requireIdentity() },
            receiptLookup: { [server] operation, _, _ in try await server.receipt(for: operation) },
            beginBackgroundTime: { {} }, isOffline: { isOffline }, reloadWidgets: { _ in }
        ).push(context: phone.context(reason))
        await model.load()
    }

    func queued(_ kind: SyncPendingOperationKind) async throws -> [PendingSyncOperationSnapshot] {
        try await phone.queued(kind)
    }

    func isIdle() async throws -> Bool { try await phone.isIdle() }

    /// Whether the person sees it. Search, Siri and the map read the same memories.
    func shows(_ deleted: Deleted) async throws -> Bool {
        let visible = try await records.load(ownerUserID: owner, includeHidden: false)
        let onScreen = model.timeline.flatMap(\.memories).map(\.snapshot.memoryID)
        #expect(Set(visible.map(\.snapshot.memoryID)) == Set(onScreen))
        switch deleted {
        case let .memory(id):
            return visible.contains { $0.snapshot.memoryID == id }
        case let .photo(photo, of: id):
            return visible.contains { $0.snapshot.memoryID == id && $0.snapshot.visibleMemoryMediaIDs.contains(photo) }
        case let .note(of: id):
            return visible.contains { $0.snapshot.memoryID == id && $0.snapshot.ownNote?.visibleBody != nil }
        }
    }
}

extension MemoryKeepingServer {
    /// Whether the partner can still see it.
    func has(_ deleted: DeletingPhone.Deleted) -> Bool {
        switch deleted {
        case let .memory(id): memories[id]?.isDeleted == false
        case let .photo(photo, of: _): memories.values.contains { !$0.isDeleted && $0.photos[photo] != nil }
        case let .note(of: id): memories[id]?.isDeleted == false && memories[id]?.note != nil
        }
    }
}
