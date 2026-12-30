import Foundation
import SwiftData
import Testing
import UIKit
@testable import PaeoniaApp

/// A new memory that the person deleted before the phone had tried to send it. Nobody but them ever saw it, so
/// nothing of it may go out.
@MainActor
struct MemoryDeletedBeforeSendingTests {
    enum Kind: CaseIterable { case ordinary, ofAVisit }

    @Test(arguments: Kind.allCases)
    func nothingOfItGoesOut(kind: Kind) async throws {
        let phone = try await DeletingPhone()
        let (visitID, partnersPhoto) = (UUID(), UUID())
        let partners = await phone.server.addPartnersMemory(of: visitID, photo: partnersPhoto)
        let (video, added) = (try phone.phone.makeVideo(), try phone.phone.makeVideo())
        let memoryID = try await phone.phone.saveMemory(
            photos: 2, video: video, of: kind == .ofAVisit ? visitID : nil
        )
        _ = try await phone.delete(.photo, of: memoryID)
        #expect(await phone.phone.edit(memoryID, title: "Loch", date: "2026-07-01", video: added))

        let deleted = try await phone.delete(.memory, of: memoryID)
        #expect(try await phone.isIdle())
        #expect(try await phone.shows(deleted) == false)
        #expect(try await phone.records.load(ownerUserID: phone.owner, memoryID: memoryID) == nil)
        #expect(phone.phone.sealedCopies.isEmpty)
        for file in [video.fileURL, added.fileURL] {
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }

        try await phone.drain()
        #expect(await phone.server.requests == 0)
        #expect(await phone.server.memories.keys.sorted { $0.uuidString < $1.uuidString } == [partners])
    }

    /// Nothing can leave a phone without a network, so the queue looking at the memory there is no try.
    @Test(arguments: [true, false])
    func aMemoryMadeOfflineCanBeDeletedOffline(isDeleted: Bool) async throws {
        let phone = try await DeletingPhone()
        let memoryID = try await phone.phone.saveMemory(photos: 1)
        for _ in 0 ..< 2 { try await phone.drain(isOffline: true) }
        #expect(await phone.server.requests == 0)
        #expect(try await phone.queued(.createMemory).map(\.hasFailedAttempt) == [true])

        if isDeleted { _ = try await phone.delete(.memory, of: memoryID) }
        try await phone.drain()
        #expect(await phone.server.memories.keys.contains(memoryID) == !isDeleted)
        #expect(await (phone.server.requests == 0) == isDeleted)
        #expect(try await phone.isIdle())
    }

    enum Interruption: CaseIterable {
        /// Every version up to 1.1 left both in the queue.
        case afterTheMemoryWasHidden
        case beforeTheMemoryWasHidden
    }

    /// The app closed right after the deletion was saved, or an earlier version saved it.
    @Test(arguments: Interruption.allCases)
    func aDeletionThatOnlyWaitsInTheQueueCounts(interruption: Interruption) async throws {
        let phone = try await DeletingPhone()
        let memoryID = try await phone.phone.saveMemory(photos: 2)
        #expect(await phone.phone.addPhoto(to: memoryID))
        try await phone.queueDeletion(of: memoryID, hiding: interruption == .afterTheMemoryWasHidden)

        try await phone.drain()
        #expect(await phone.server.requests == 0)
        #expect(try await phone.isIdle())
        #expect(try await phone.records.load(ownerUserID: phone.owner, memoryID: memoryID) == nil)
        #expect(try await phone.shows(.memory(memoryID)) == false)
    }

    /// Both partners' phones pick the same ID for the memory of a call, so the partner can have made it already.
    /// The deletion goes to the server, as it always did, and the person's photo doesn't.
    @Test(arguments: [true, false])
    func theDeletionOfACallsMemoryStillGoes(hasPartnersPhoto: Bool) async throws {
        let phone = try await DeletingPhone()
        let callID = UUID()
        let (memoryID, partnersPhoto) = (MemoriesViewModel.callMemoryID(callID), UUID())
        if hasPartnersPhoto { _ = await phone.server.addPartnersMemory(memoryID, photo: partnersPhoto) }
        try await phone.saveCallPhoto(callID, in: memoryID)

        let deleted = try await phone.delete(.memory, of: memoryID)
        #expect(try await phone.queued(.createMemory).isEmpty)
        #expect(try await phone.shows(deleted) == false)
        for _ in 0 ..< 2 { try await phone.drain() }

        #expect(await !phone.server.has(deleted))
        #expect(await phone.server.memories.count == (hasPartnersPhoto ? 1 : 0))
        #expect(await phone.server.everShown.isSubset(of: [partnersPhoto]))
        #expect(try await phone.shows(deleted) == false)
        #expect(try await phone.isIdle())
    }

    /// The first try got through and its answer was lost. After 40 days without a subscription the phone gives the
    /// memory a fresh try, and then it looks as if there never was one.
    @Test func aMemoryThatMayHaveArrivedLongAgoIsDeletedOnTheServer() async throws {
        let phone = try await DeletingPhone()
        let memoryID = try await phone.phone.saveMemory(photos: 1)
        try await phone.first(.thatArrived)
        try await phone.pass(days: 40)
        try await phone.start()
        #expect(try await phone.queued(.createMemory).map(\.attemptCount) == [0])

        let deleted = try await phone.delete(.memory, of: memoryID)
        #expect(await phone.server.has(deleted))
        for _ in 0 ..< 2 { try await phone.drain() }
        #expect(await !phone.server.has(deleted))
        #expect(try await phone.shows(deleted) == false)
        #expect(try await phone.queued(.hideMemory).isEmpty)
        // Too old to ask about, so it can end under "Unconfirmed changes". It must not wait for another try.
        #expect(try await phone.queued(.createMemory).allSatisfy { $0.status == .unconfirmed })
    }

    /// The person deletes the memory while its photo goes up. The partner hears nothing about it, unless an earlier
    /// try whose answer was lost can have shown it to them.
    @Test(arguments: [true, false])
    func aMemoryDeletedWhileItsPhotoGoesUpIsNotSent(isFirstTry: Bool) async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory(photos: 1)
        if !isFirstTry {
            await phone.server.loseNextAnswer()
            try await phone.drain()
        }
        let memory = try #require(phone.model.record(for: memoryID))
        await phone.uploads.refuse(nil) { [phone] in await phone.model.deleteMemory(memory) }
        for _ in 0 ..< 2 { try await phone.drain(.manualRefresh) }

        #expect(await phone.server.everShown.isEmpty == isFirstTry)
        #expect(await phone.server.hides == (isFirstTry ? 0 : 1))
        #expect(phone.model.record(for: memoryID) == nil)
        #expect(phone.sealedCopies.isEmpty)
        #expect(try await phone.isIdle())
    }

    enum Place: CaseIterable { case ordinary, inThePartnersOfTheSameVisit, ofACall }

    /// The first try got through and its answer was lost. Then the person took a photo out on their iPad, and the
    /// server deleted its file. The memory is there all the same.
    @Test(arguments: Place.allCases)
    func aFileThatIsGoneDoesNotMeanThatTheMemoryNeverArrived(place: Place) async throws {
        let phone = try await DeletingPhone()
        let (visitID, callID, partnersPhoto) = (UUID(), UUID(), UUID())
        let partners = await phone.server.addPartnersMemory(of: visitID, photo: partnersPhoto)
        let memoryID: UUID
        if place == .ofACall {
            memoryID = MemoriesViewModel.callMemoryID(callID)
            try await phone.saveCallPhoto(callID, in: memoryID)
        } else {
            memoryID = try await phone.phone.saveMemory(photos: 2, of: place == .ordinary ? nil : visitID)
        }
        try await phone.first(.thatArrived)
        let photo = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMedia.first)
        await phone.server.change(place == .inThePartnersOfTheSameVisit ? partners : memoryID) {
            #expect($0.photos.removeValue(forKey: photo.memoryMediaID) != nil)
        }
        await phone.server.clear([photo.mediaAssetID])

        let deleted = try await phone.delete(.memory, of: memoryID)
        for _ in 0 ..< 2 { try await phone.drain() }
        #expect(await !phone.server.has(deleted))
        #expect(await phone.server.memories[partners]?.photos == [partnersPhoto: partnersPhoto])
        #expect(await phone.server.memories[partners]?.isDeleted == false)
        #expect(try await phone.shows(deleted) == false)
        #expect(try await phone.isIdle())
        #expect(phone.phone.sealedCopies.isEmpty)
    }

    /// The memory itself never got there, and after a week the server deleted its files.
    @Test func aMemoryWhoseFilesTheServerClearedEndsWithItsDeletion() async throws {
        let phone = try await DeletingPhone()
        let memoryID = try await phone.phone.saveMemory(photos: 2)
        try await phone.first(.inVain)
        await phone.server.clear(phone.model.record(for: memoryID)?.snapshot.visibleMedia.map(\.mediaAssetID) ?? [])

        let deleted = try await phone.delete(.memory, of: memoryID)
        for _ in 0 ..< 2 { try await phone.drain() }
        #expect(await phone.server.everShown.isEmpty)
        #expect(try await phone.shows(deleted) == false)
        #expect(try await phone.records.load(ownerUserID: phone.owner, memoryID: memoryID) == nil)
        #expect(try await phone.isIdle())
        #expect(phone.phone.sealedCopies.isEmpty)
    }

    /// The queue starts sending the memory at the same moment. The services have a queue each over the same store,
    /// like in the app. Either the send starts and the deletion waits behind it, or neither is there any more.
    /// The deletion is saved first, because a send starts faster than that, and then the two would never meet.
    @Test func aSendAndADeletionNeverBothWin() async throws {
        let phone = try await DeletingPhone()
        for _ in 0 ..< 40 {
            let memoryID = try await phone.phone.saveMemory()
            let create = try #require(try await phone.queued(.createMemory).first)
            try await phone.queueDeletion(of: memoryID, hiding: true)
            let sender = SwiftDataPendingSyncOperationRepository(container: phone.phone.container)
            async let claim: Void = sender.markSending(clientOperationID: create.operation.id, at: Date())
            async let removal = phone.records.removeUnsent(
                ownerUserID: phone.owner, memoryID: memoryID, from: phone.phone.queue, isKnownUnsent: false
            )
            let isRemoved = try await !removal.isEmpty
            let isSending = (try? await claim) != nil
            #expect(isSending != isRemoved)
            #expect(try await phone.queued(.createMemory).map(\.status) == (isSending ? [.sending] : []))
            #expect(try await phone.queued(.hideMemory).count == (isSending ? 1 : 0))
            try phone.takeOutOfQueue(.createMemory)
            try phone.takeOutOfQueue(.hideMemory)
        }
    }
}

extension DeletingPhone {
    /// Saves the deletion, and leaves the rest of the queue as it is.
    func queueDeletion(of memoryID: UUID, hiding: Bool) async throws {
        try await phone.queue.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: SyncClientOperation(clientID: UUID(), clientSequence: 60),
            operationKind: .hideMemory, idempotencyScope: "memory:\(memoryID.uuidString.lowercased())",
            requestData: JSONEncoder().encode(HideMemoryOperationPayload(memoryID: memoryID, expectedRevision: 1))
        ))
        guard hiding else { return }
        let context = ModelContext(phone.container)
        for memory in try context.fetch(FetchDescriptor<LocalMemoryRecord>()) where memory.memoryID == memoryID {
            (memory.deletedAt, memory.syncStatusRawValue) = (Date(), SyncRecordStatus.pendingDelete.rawValue)
        }
        try context.save()
        MemoryRecordCache.shared.invalidate(container: phone.container, ownerUserID: owner)
        await model.load()
    }

    /// A photo from the call that the person kept.
    func saveCallPhoto(_ callID: UUID, in memoryID: UUID) async throws {
        let photo = MemoryDraftMedia.photos([makeMemoryTestImageData(color: .systemPink)])
        let sample = try await phone.saveMemory(photos: photo.count)
        let made = try #require(try await queued(.createMemory).first?.requestData)
        let payload = try JSONDecoder().decode(CreateMemoryOperationPayload.self, from: made)
        try takeOutOfQueue(.createMemory)
        try await records.remove(ownerUserID: owner, memoryID: sample)
        _ = try await phone.service.createMemory(
            ownerUserID: owner, coupleID: phone.couple, memoryID: memoryID, title: "Call", memoryDate: "2026-06-30",
            noteBody: nil, optimisticMedia: payload.optimisticMedia, uploads: payload.uploads, callID: callID,
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 40)
        )
        await model.load()
    }
}
