import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// A memory that waits to be sent is only on this phone. It goes with its own content also when the phone
/// emptied its memories in the meantime, as it does after a lost key. Every build up to 1.1 did that after a
/// subscription that ended and came back too.
@MainActor
struct MemoryAfterLapseTests {
    private typealias Keys = EncryptionAccessState.HistoryAccess

    private let phone: RefusalPhone
    private let keys = Keys(archive: UUID(), revision: UUID())

    init() async throws {
        phone = try await RefusalPhone()
        try await phone.open(keys)
    }

    enum Meanwhile: CaseIterable {
        case nothing
        case theSubscriptionEnded
        /// It emptied the memory, and the update finds it like that.
        case anEarlierBuildLapsed
        case aNewKey
    }

    private func pass(_ meanwhile: Meanwhile) async throws {
        switch meanwhile {
        case .nothing:
            try await phone.open(keys)
        case .theSubscriptionEnded:
            try await phone.lapse()
            try await phone.open(keys)
        case .anEarlierBuildLapsed:
            try await phone.emptyMemories()
            try await phone.open(keys)
        case .aNewKey:
            try await phone.open(Keys(archive: UUID(), revision: UUID()))
        }
        await phone.model.load()
    }

    @Test(arguments: Meanwhile.allCases)
    func aWaitingMemoryIsSentAsThePersonLeftIt(meanwhile: Meanwhile) async throws {
        let (memoryID, removed) = try await editedMemory()
        let before = try #require(phone.model.record(for: memoryID))
        #expect(before.snapshot.visibleMemoryMediaIDs.count == 3)

        try await pass(meanwhile)
        #expect(phone.model.record(for: memoryID) == before)
        for _ in 0 ..< 3 { try await phone.drain(.manualRefresh) }

        let sent = try #require(await phone.server.memories[memoryID])
        #expect(Set(sent.memoryMediaIDs) == Set(before.snapshot.visibleMemoryMediaIDs))
        let edit = try #require(await phone.server.updates.last)
        #expect(edit.title == "Loch")
        #expect(edit.photoDescriptions.map(\.text) == ["The boat"])
        #expect(await phone.server.creates.last?.payload.noteBody == "Cold water")
        #expect(await phone.server.everShown.contains(removed) == false)
        #expect(await phone.uploads.tried.contains(removed) == false)
        #expect(phone.model.record(for: memoryID)?.snapshot.isUnavailable == false)
        #expect(try await phone.isIdle())
    }

    /// Two photos and a note, and then an edit of everything that takes one photo out and adds two.
    private func editedMemory() async throws -> (id: UUID, removed: UUID) {
        let memoryID = try await phone.saveMemory(photos: 2, note: "Cold water")
        let base = try #require(phone.model.record(for: memoryID))
        let (removed, kept) = (base.snapshot.visibleMedia[0], base.snapshot.visibleMedia[1])
        #expect(await phone.model.saveEdits(MemoryEdit(
            existingDescriptions: [kept.mediaAssetID: "The boat"], base: base, title: "Loch", date: "2026-07-01",
            note: "Warm water", newMedia: phone.twoPhotos(), removedMedia: [removed],
            place: MemoryVisitJoinTests.place("Loch Ness")
        )).isSaved)
        return (memoryID, removed.memoryMediaID)
    }

    /// Earlier builds left a removed photo in the write, and only the queued removal to say it.
    @Test(arguments: Meanwhile.allCases)
    func aPhotoRemovedOnAnEarlierBuildIsNeverSent(meanwhile: Meanwhile) async throws {
        let memoryID = try await phone.saveMemory(photos: 2)
        let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        let create = try #require(try await phone.queued(.createMemory).first)
        try await phone.remove(photos[0], from: memoryID)
        try await phone.queue.rewrite([create.operation.id: #require(create.requestData)], discarding: [])

        try await pass(meanwhile)
        #expect(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs == [photos[1]])
        for _ in 0 ..< 3 { try await phone.drain(.manualRefresh) }

        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs == [photos[1]])
        #expect(await phone.server.everShown == [photos[1]])
        #expect(await phone.uploads.tried.contains(photos[0]) == false)
        #expect(try await phone.isIdle())
    }

    /// The partner already saved the visit, so the server puts the photos into their memory. An empty copy
    /// on the phone would take every one of them out again.
    @Test(arguments: Meanwhile.allCases)
    func aVisitsMemoryJoinsThePartnersWithAllItsPhotos(meanwhile: Meanwhile) async throws {
        let (partner, partnerPhoto, visitID, joinedID) = (UUID(), UUID(), UUID(), UUID())
        let server = VisitJoinServer(
            me: phone.owner, partner: partner, coupleID: phone.couple, joinedID: joinedID, visitID: visitID,
            uploads: phone.uploads
        )
        await server.useEncryptedJoin()
        await server.seedPartner(photo: partnerPhoto)
        let memoryID = try await phone.saveMemory(photos: 2, of: visitID)
        #expect(await phone.addPhoto(to: memoryID))
        await phone.removePhotos(from: memoryID, count: 1)
        let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        #expect(photos.count == 2)

        try await pass(meanwhile)
        for _ in 0 ..< 3 { try await phone.drain(.manualRefresh, to: server) }

        #expect(await Set(server.visibleLinks(of: phone.owner)) == Set(photos))
        #expect(await Set(server.everAdded) == Set(photos))
        #expect(await server.visiblePhotos(of: partner) == [partnerPhoto])
        #expect(await server.notes[phone.owner]?.body == "Lake\n\nCold water")
        #expect(try await phone.records.load(ownerUserID: phone.owner, memoryID: memoryID) == nil)
        #expect(phone.model.record(for: joinedID)?.snapshot.isUnavailable == false)
        #expect(try await phone.isIdle())
    }

    /// Nothing sends a refused memory but the person, who needs to see it to do that.
    @Test(arguments: Meanwhile.allCases)
    func aRefusedMemoryCanBeSentAgain(meanwhile: Meanwhile) async throws {
        let memoryID = try await phone.saveMemory(photos: 1)
        await phone.server.refuse(MemoryRefusal.check)
        try await phone.drain()
        #expect(phone.model.notSentMemoryIDs.contains(memoryID))
        await phone.server.refuse(nil)

        try await pass(meanwhile)
        #expect(phone.model.notSentMemoryIDs.contains(memoryID))
        try await phone.service.sendAgain(
            ownerUserID: phone.owner, memoryID: memoryID,
            privacyToken: LocalPrivacyWriteGuard.shared.token(ownerUserID: phone.owner)
        )
        try await phone.drain(.manualRefresh)

        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs.count == 1)
        #expect(try await phone.isIdle())
    }

    /// How an earlier build left a memory that it stopped at every try, and then gave up on.
    enum Stopped: CaseIterable {
        case waiting, triedWithoutInternetFirst, unconfirmed
    }

    /// The server's receipts last 30 days, so the phone can't ask about an older try. An earlier build
    /// stopped the emptied memory before it left the phone, and the server takes a memory's ID only once.
    @Test(arguments: Stopped.allCases)
    func aMemoryThatHasBeenStuckForWeeksIsSent(stopped: Stopped) async throws {
        let memoryID = try await phone.saveMemory(photos: 1)
        #expect(await phone.edit(memoryID, title: "Loch", date: "2026-06-30"))
        try phone.changeQueue { write in
            // The app notes the couple when it queues a write, from keys that this phone doesn't have.
            write.idempotencyScope = PendingSyncScope(name: write.idempotencyScope, coupleID: phone.couple).stored
            write.localCreatedAt = write.localCreatedAt.addingTimeInterval(-40 * 86_400)
            write.markRetryableFailure(.awaitingAccess(afterSending: true), nextRetryAt: nil)
            if stopped != .waiting { write.attemptCount = 1 }
            if stopped == .unconfirmed { write.status = .unconfirmed }
        }
        try await phone.emptyMemories()

        try await phone.open(keys)
        for _ in 0 ..< 3 {
            try await phone.drain(.manualRefresh) { _, _, _ in throw ContentProtectionError.expired }
        }

        #expect(await phone.server.updates.last?.title == "Loch")
        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs.count == 1)
        #expect(try await phone.isIdle())
    }
}

extension MemoryAfterLapseTests {
    /// What the server has stays readable too, because the same key opens it.
    @Test func aLapseIsNoLostKey() async throws {
        let shared = try await phone.receiveMemory()
        try await phone.lapse()
        #expect(try await phone.open(keys))
        #expect(try await phone.records.load(ownerUserID: phone.owner, memoryID: shared)?.snapshot.title == "Shared")
    }

    @Test(arguments: [true, false])
    func aKeyLostWhileTheSubscriptionWasAwayStillCounts(isKept: Bool) async throws {
        let shared = try await phone.receiveMemory()
        try await phone.lapse()
        var next = Keys(archive: UUID(), revision: UUID())
        if isKept { next.priorArchives = [keys.archive] }
        try await phone.open(next)
        let memory = try await phone.records.load(ownerUserID: phone.owner, memoryID: shared)
        #expect(memory?.snapshot.isUnavailable == !isKept)
    }

    enum End: CaseIterable {
        case newPartner, samePartnerAgain, signOutOrDeletedAccount
    }

    /// The relationship ends while a memory waits, before or after a lapse.
    @Test(arguments: End.allCases, Meanwhile.allCases)
    func nothingOfAnEarlierRelationshipIsLeftToSend(end: End, meanwhile: Meanwhile) async throws {
        let memoryID = try await phone.saveMemory(photos: 1)
        #expect(await phone.addPhoto(to: memoryID))
        try await pass(meanwhile)

        let store = SwiftDataLocalPrivacyRecordStore(container: phone.container)
        if end == .signOutOrDeletedAccount {
            try await store.purgeDepartingUser(ownerUserID: phone.owner)
        } else {
            try await store.purgeRelationshipContent(ownerUserID: phone.owner, clearAccessSnapshot: true)
        }
        try await phone.open(keys, of: end == .newPartner ? UUID() : phone.couple)
        try await phone.drain(.manualRefresh)

        #expect(try await phone.records.load(ownerUserID: phone.owner, includeHidden: true).isEmpty)
        #expect(await phone.server.creates.isEmpty)
        #expect(await phone.uploads.tried.isEmpty)
        #expect(try await phone.isIdle())
    }

    enum Other: CaseIterable { case couple, account }

    /// A phone that held two relationships under 1.0 can still have an unsent memory of the first one. It
    /// stays empty and in line when the keys of another couple open, or those of another account.
    @Test(arguments: Other.allCases)
    func aMemoryOfAnEarlierRelationshipStaysEmpty(other: Other) async throws {
        let memoryID = try await phone.saveMemory(photos: 1)
        try phone.changeQueue { $0.localCreatedAt = $0.localCreatedAt.addingTimeInterval(-40 * 86_400) }
        try await phone.emptyMemories()
        let queued = try await phone.queued(.createMemory)

        let next = UUID()
        switch other {
        case .couple: try await phone.open(keys, of: next)
        case .account: try await phone.open(keys, for: next)
        }

        let left = try await phone.records.load(ownerUserID: phone.owner, memoryID: memoryID)
        #expect(left?.snapshot.isUnavailable == true)
        #expect(try await phone.queued(.createMemory) == queued)
        let identity = EncryptionIdentity(
            userID: phone.owner, deviceID: UUID(), coupleID: next, partnerID: UUID(), epochID: UUID()
        )
        #expect(throws: ContentProtectionError.unverified) {
            try PendingSyncAccess { identity }.authorize(
                #require(queued.first), in: SyncSession(userID: phone.owner, activeCoupleID: next)
            )
        }
    }

    /// A call's memory has the same ID on both phones. When the partner's can't be opened here, this phone
    /// doesn't put its own words over it.
    @Test func aPartnersMemoryThatCannotBeOpenedStaysClosed() async throws {
        let memoryID = try await phone.saveMemory(photos: 1)
        try await phone.records.saveRemote(
            [.fixture(
                ownerUserID: UUID(), memoryID: memoryID, coupleID: phone.couple, title: nil, syncUpdatedAt: Date()
            )],
            ownerUserID: phone.owner, mergePolicy: .preserveLocalChanges
        )
        try await phone.open(keys)
        let memory = try await phone.records.load(ownerUserID: phone.owner, memoryID: memoryID)
        #expect(memory?.snapshot.isUnavailable == true)
    }
}

private extension RefusalPhone {
    /// The keys open, which happens at every launch.
    @discardableResult
    func open(
        _ keys: EncryptionAccessState.HistoryAccess, of couple: UUID? = nil, for owner: UUID? = nil
    ) async throws -> Bool {
        try await HistoryRefresh(
            container: container, chats: FileThreadChatCache(directoryURL: folder.appending(path: "chats")),
            stories: FileStoriesCache(directoryURL: folder.appending(path: "stories"), mediaCache: nil),
            reactions: FileReactionsCache(directoryURL: folder.appending(path: "reactions"))
        ).refresh(owner: owner ?? self.owner, couple: couple ?? self.couple, history: keys)
    }

    /// The subscription ends, and the paywall hides the relationship.
    func lapse() async throws {
        try await SwiftDataLocalPrivacyRecordStore(container: container).hideRelationshipAccess(ownerUserID: owner)
    }

    func emptyMemories() async throws {
        let context = ModelContext(container)
        try SwiftDataMemoryRecordRepository.redactHistory(owner: owner, couple: couple, in: context)
        try context.save()
        MemoryRecordCache.shared.clear(ownerUserID: owner)
        #expect(try await records.load(ownerUserID: owner, includeHidden: true).allSatisfy(\.snapshot.isUnavailable))
    }

    /// A memory that the partner made and both have.
    func receiveMemory() async throws -> UUID {
        let memoryID = UUID()
        try await records.saveRemote(
            [.fixture(
                ownerUserID: UUID(), memoryID: memoryID, coupleID: couple, title: "Shared", syncUpdatedAt: Date()
            )],
            ownerUserID: owner, mergePolicy: .preserveLocalChanges
        )
        return memoryID
    }

    func queued(_ kind: SyncPendingOperationKind) async throws -> [PendingSyncOperationSnapshot] {
        try await queue.operationsForMediaRetention(ownerUserID: owner, kind: kind) ?? []
    }

    func changeQueue(_ change: (LocalPendingSyncOperation) -> Void) throws {
        let context = ModelContext(container)
        try context.fetch(FetchDescriptor<LocalPendingSyncOperation>()).forEach(change)
        try context.save()
        PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: owner)
    }
}
