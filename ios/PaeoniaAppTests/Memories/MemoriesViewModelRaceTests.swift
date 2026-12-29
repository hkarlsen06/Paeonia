import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// Saves that overlap, slow reads, and the partner changing or deleting a memory
/// while this person works on it.
@MainActor
struct MemoriesViewModelRaceTests {
    @Test func aSecondSaveWhileTheFirstIsSavingIsRefused() async throws {
        let pendingStore = InMemoryPendingSyncOperationRepository()
        let service = GatedMemoryDataService(
            base: MemoryDataService(memoryStore: InMemoryMemoryRecordRepository(), pendingOperationStore: pendingStore)
        )
        let viewModel = MemoriesViewModel(
            memoryService: service, operationProvider: MemoryTestOperationProvider(),
            mediaImageCache: nil, draftStore: makeIsolatedMemoryDraftStore()
        )
        let userID = UUID()
        await viewModel.configure(currentUserID: userID, coupleID: UUID())
        let photo = makeImageData()

        // The first save holds in the read that follows its write.
        await service.holdNextLoad()
        let first = Task {
            await viewModel.createMemory(
                title: "Beach", date: "2026-06-30", note: "", media: MemoryDraftMedia.photos([photo])
            )
        }
        await service.waitUntilHolding()
        let second = await viewModel.createMemory(
            title: "Beach", date: "2026-06-30", note: "", media: MemoryDraftMedia.photos([photo])
        )
        await service.release()

        #expect(!second)
        #expect(await first.value)
        #expect(viewModel.timeline.flatMap(\.memories).count == 1)
        #expect(try await pendingStore.inFlightOperations(ownerUserID: userID, kind: .createMemory).count == 1)
    }

    @Test func theSamePhotoPickedTwiceIsUploadedTwice() async throws {
        let env = makeEnvironment()
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        let photo = makeImageData()

        let saved = await env.viewModel.createMemory(
            title: "Twice",
            date: "2026-06-30",
            note: "",
            media: MemoryDraftMedia.photos([photo, photo])
        )

        #expect(saved)
        // The server refuses the same upload twice in one memory, so each pick needs its own.
        let record = try #require(env.viewModel.timeline.flatMap(\.memories).first)
        #expect(Set(record.snapshot.visibleMediaAssetIDs).count == 2)
        let queued = try await env.pendingStore.inFlightOperations(ownerUserID: env.userID, kind: .createMemory)
        #expect(Set(queued.flatMap(MemoryQueuedUploads.uploads(in:)).map(\.mediaAssetID)).count == 2)
    }

    @Test func editingTheNoteKeepsATitleThePartnerChangedMeanwhile() async throws {
        let env = makeEnvironment()
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        _ = await env.viewModel.createMemory(title: "Trip", date: "2026-06-30", note: "First", media: [])
        let openedWith = try #require(env.viewModel.timeline.flatMap(\.memories).first)
        try await env.memoryStore.saveRemote(
            [.fixture(
                ownerUserID: env.userID,
                memoryID: openedWith.snapshot.memoryID,
                coupleID: env.coupleID,
                title: "Partner's title",
                revision: 2,
                ownNoteRevision: 1,
                syncUpdatedAt: Date(timeIntervalSince1970: 500)
            )],
            ownerUserID: env.userID,
            mergePolicy: .overwriteLocalChanges
        )
        await env.viewModel.load()

        let saved = await env.viewModel.saveEdits(MemoryEdit(
            base: openedWith,
            title: "Trip",
            date: "2026-06-30",
            note: "Second thoughts",
            newMedia: [],
            removedMedia: [],
            place: openedWith.snapshot.place
        ))

        #expect(saved.isSaved)
        let updated = try #require(env.viewModel.record(for: openedWith.snapshot.memoryID))
        #expect(updated.snapshot.title == "Partner's title")
        #expect(updated.snapshot.ownNote?.body == "Second thoughts")
        let titleWrites = try await env.pendingStore.inFlightOperations(ownerUserID: env.userID, kind: .updateMemory)
        #expect(titleWrites.isEmpty)
    }

    @Test func aSlowReadCannotPutOlderMemoriesBackOnScreen() async throws {
        let service = GatedMemoryDataService(
            base: MemoryDataService(
                memoryStore: InMemoryMemoryRecordRepository(),
                pendingOperationStore: InMemoryPendingSyncOperationRepository()
            )
        )
        let viewModel = MemoriesViewModel(
            memoryService: service,
            operationProvider: MemoryTestOperationProvider(),
            mediaImageCache: nil,
            draftStore: makeIsolatedMemoryDraftStore()
        )
        await viewModel.configure(currentUserID: UUID(), coupleID: UUID())

        await service.holdNextLoad()
        let staleLoad = Task { await viewModel.load() }
        await service.waitUntilHolding()
        _ = await viewModel.createMemory(title: "New", date: "2026-06-30", note: "Note", media: [])
        #expect(viewModel.timeline.flatMap(\.memories).count == 1)

        await service.release()
        await staleLoad.value

        #expect(viewModel.timeline.flatMap(\.memories).count == 1)
    }

    /// The store's changes start a read of their own while a save reads. The form looks its memory up as soon as
    /// the save ends, and without it the memory opens with no moment (`MemoryMoment`).
    @Test func everySaveInARowEndsWithItsMemoryOnTheTimeline() async throws {
        let service = GatedMemoryDataService(
            base: MemoryDataService(
                memoryStore: InMemoryMemoryRecordRepository(),
                pendingOperationStore: InMemoryPendingSyncOperationRepository()
            )
        )
        let viewModel = MemoriesViewModel(
            memoryService: service, operationProvider: MemoryTestOperationProvider(),
            mediaImageCache: nil, draftStore: makeIsolatedMemoryDraftStore()
        )
        await viewModel.configure(currentUserID: UUID(), coupleID: UUID())
        // The server never answers here, so the read after each sync can't take a hold meant for another.
        let (unanswered, server) = AsyncStream<Void>.makeStream()
        viewModel.setLocalChangeSyncHandler { for await _ in unanswered {} }
        defer { server.finish() }

        for title in ["First", "Second", "Third"] {
            let memoryID = UUID()
            await service.holdNextLoad()
            let save = Task {
                let saved = await viewModel.createMemory(
                    memoryID: memoryID, title: title, date: "2026-06-30", note: "Note", media: []
                )
                return saved ? viewModel.record(for: memoryID)?.snapshot.title : nil
            }
            await service.waitUntilHolding()
            await service.holdNextLoad()
            let readAfterChange = Task { await viewModel.load() }
            await service.waitUntilHolding(2)

            await service.release()
            #expect(await save.value == title)

            await service.release()
            await readAfterChange.value
        }
        #expect(viewModel.timeline.flatMap(\.memories).count == 3)
    }

    /// The person saves a note on their visit memory just as its create joins the partner's memory
    /// for the visit, which takes this phone's copy away.
    @Test func aNoteSavedAsTheMemoryJoinsThePartnersDoesNotSayItWasDeleted() async throws {
        let store = InMemoryMemoryRecordRepository()
        let service = GatedMemoryDataService(
            base: MemoryDataService(memoryStore: store, pendingOperationStore: InMemoryPendingSyncOperationRepository())
        )
        let viewModel = MemoriesViewModel(
            memoryService: service, operationProvider: MemoryTestOperationProvider(),
            mediaImageCache: nil, draftStore: makeIsolatedMemoryDraftStore()
        )
        let (userID, partnerID, coupleID, visitID, partnersMemory) = (UUID(), UUID(), UUID(), UUID(), UUID())
        await viewModel.configure(currentUserID: userID, coupleID: coupleID)
        _ = await viewModel.createMemory(
            title: "Bergen", date: "2026-06-30", note: "Rain", media: [], visitID: visitID
        )
        let waiting = try #require(viewModel.timeline.flatMap(\.memories).first)
        try await store.saveRemote(
            [visitMemoryRow(memoryID: partnersMemory, coupleID: coupleID, by: partnerID, visitID: visitID)],
            ownerUserID: userID, mergePolicy: .preserveLocalChanges
        )
        await viewModel.load()
        await service.runBeforeNextNoteWrite {
            await store.remove(ownerUserID: userID, memoryID: waiting.snapshot.memoryID)
        }

        let saved = await viewModel.saveEdits(MemoryEdit(
            base: waiting, title: "Bergen", date: "2026-06-30", note: "Rain all week",
            newMedia: [], removedMedia: [], place: nil
        ))

        #expect(!saved.isSaved)
        #expect(viewModel.notice == nil)
        #expect(viewModel.record(for: waiting.snapshot.memoryID)?.snapshot.memoryID == partnersMemory)
    }

    private func visitMemoryRow(memoryID: UUID, coupleID: UUID, by owner: UUID, visitID: UUID) -> MemoryRemoteRow {
        var row = MemoryRemoteRow.fixture(
            ownerUserID: owner, memoryID: memoryID, coupleID: coupleID, title: "Trip", memoryDate: "2026-07-01",
            syncUpdatedAt: Date(timeIntervalSince1970: 50)
        )
        row.visitID = visitID
        return row
    }

    @Test func deletingAMemoryThePartnerAlreadyDeletedIsQuiet() async throws {
        let env = makeEnvironment()
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        _ = await env.viewModel.createMemory(title: "Trip", date: "2026-06-30", note: "Note", media: [])
        let record = try #require(env.viewModel.timeline.flatMap(\.memories).first)
        try await env.memoryStore.saveRemote(
            [.fixture(
                ownerUserID: env.userID,
                memoryID: record.snapshot.memoryID,
                coupleID: env.coupleID,
                title: "Trip",
                revision: 2,
                deletedAt: Date(timeIntervalSince1970: 600),
                syncUpdatedAt: Date(timeIntervalSince1970: 600)
            )],
            ownerUserID: env.userID,
            mergePolicy: .overwriteLocalChanges
        )

        await env.viewModel.deleteMemory(record)

        #expect(env.viewModel.notice == nil)
        #expect(env.viewModel.timeline.isEmpty)
        let deletes = try await env.pendingStore.inFlightOperations(ownerUserID: env.userID, kind: .hideMemory)
        #expect(deletes.isEmpty)
    }

    @Test func addingPhotosToAMemoryThePartnerDeletedQueuesNothing() async throws {
        let env = makeEnvironment()
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        _ = await env.viewModel.createMemory(title: "Trip", date: "2026-06-30", note: "Note", media: [])
        let record = try #require(env.viewModel.timeline.flatMap(\.memories).first)
        try await env.memoryStore.saveRemote(
            [.fixture(
                ownerUserID: env.userID,
                memoryID: record.snapshot.memoryID,
                coupleID: env.coupleID,
                title: "Trip",
                revision: 2,
                deletedAt: Date(timeIntervalSince1970: 600),
                syncUpdatedAt: Date(timeIntervalSince1970: 600)
            )],
            ownerUserID: env.userID,
            mergePolicy: .overwriteLocalChanges
        )

        let saved = await env.viewModel.saveEdits(MemoryEdit(
            base: record,
            title: "Trip",
            date: "2026-06-30",
            note: "Note",
            newMedia: MemoryDraftMedia.photos([makeImageData()]),
            removedMedia: [],
            place: record.snapshot.place
        ))

        #expect(!saved.isSaved)
        #expect(env.viewModel.notice == .memoryRemoved)
        let attaches = try await env.pendingStore.inFlightOperations(ownerUserID: env.userID, kind: .attachMemoryMedia)
        #expect(attaches.isEmpty)
    }

    // MARK: - Environment

    private func makeEnvironment() -> MemoriesTestEnvironment {
        makeMemoriesTestEnvironment(imageProvider: nil, photoSaver: MemoryTestPhotoSaver(), draftStore: nil)
    }

    private func makeImageData() -> Data {
        makeMemoryTestImageData(color: .systemPink)
    }
}
