import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

@MainActor
struct MemoriesViewModelTests {
    @Test func createNoteOnlyMemoryShowsInTimelineAndQueuesWrite() async throws {
        let env = makeEnvironment()
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)

        let saved = await env.viewModel.createMemory(
            title: "  First trip  ",
            date: "2026-06-30",
            note: "  We made it.  ",
            media: []
        )

        #expect(saved)
        let memories = env.viewModel.timeline.flatMap(\.memories)
        #expect(memories.count == 1)
        let record = try #require(memories.first)
        #expect(record.snapshot.title == "First trip")
        #expect(record.snapshot.ownNote?.body == "We made it.")
        #expect(record.syncStatus == .dirty)

        let queued = try await env.pendingStore.inFlightOperations(
            ownerUserID: env.userID,
            kind: .createMemory
        )
        #expect(queued.count == 1)
    }

    @Test func addPhotosCachesTheImageForImmediateDisplay() async throws {
        let env = makeEnvironment()
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        _ = await env.viewModel.createMemory(title: "Trip", date: "2026-06-30", note: "First", media: [])
        let record = try #require(env.viewModel.timeline.flatMap(\.memories).first)

        let added = await env.viewModel.saveEdits(MemoryEdit(
            base: record,
            title: "Trip",
            date: "2026-06-30",
            note: "First",
            newMedia: MemoryDraftMedia.photos([makeMemoryTestImageData(color: .systemPink)]),
            removedMedia: [],
            place: record.snapshot.place
        ))

        #expect(added.isSaved)
        let updated = try #require(env.viewModel.timeline.flatMap(\.memories).first)
        #expect(updated.snapshot.media.count == 1)
        #expect(updated.snapshot.visibleMediaAssetIDs.count == 1)
        let cachedAssetIDs = await env.imageCache.cachedMediaAssetIDs
        #expect(cachedAssetIDs == updated.snapshot.visibleMediaAssetIDs)
    }

    @Test func deleteMemoryRemovesItFromTheTimeline() async throws {
        let env = makeEnvironment()
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        _ = await env.viewModel.createMemory(title: "Trip", date: "2026-06-30", note: "Note", media: [])
        let record = try #require(env.viewModel.timeline.flatMap(\.memories).first)

        await env.viewModel.deleteMemory(record)

        #expect(env.viewModel.timeline.isEmpty)
    }

    @Test func anUpdateCanLeaveThisPersonsMemoriesFromTwoCouplesOnThePhone() async throws {
        let env = makeEnvironment()
        let earlier = UUID()
        let rows = [earlier, env.coupleID].map {
            MemoryRemoteRow.fixture(
                ownerUserID: env.userID, memoryID: UUID(), coupleID: $0, title: "Trip", syncUpdatedAt: .now
            )
        }
        try await env.memoryStore.saveRemote(rows, ownerUserID: env.userID, mergePolicy: .preserveLocalChanges)

        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        #expect(env.viewModel.timeline.flatMap(\.memories).map(\.snapshot.coupleID) == [env.coupleID])
        #expect(try await env.viewModel.storedVisibleRecord(rows[0].memoryID) == nil)

        env.viewModel.updateContext(coupleID: earlier)
        #expect(env.viewModel.timeline.isEmpty)
        await waitUntil { env.viewModel.record(for: rows[0].memoryID) != nil }
        #expect(env.viewModel.timeline.flatMap(\.memories).map(\.snapshot.coupleID) == [earlier])
    }

    @Test func observeStoreChangesShowsAPartnersMemoryAndRemovesItWhenHidden() async throws {
        let env = makeEnvironment()
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        let observer = Task { await env.viewModel.observeStoreChanges() }
        let memoryID = UUID()
        func row(deletedAt: Date? = nil, revision: Int) -> MemoryRemoteRow {
            .fixture(
                ownerUserID: env.userID,
                memoryID: memoryID,
                coupleID: env.coupleID,
                title: "From my partner",
                revision: revision,
                deletedAt: deletedAt,
                syncUpdatedAt: Date(timeIntervalSince1970: 100)
            )
        }

        try await env.memoryStore.saveRemote(
            [row(revision: 1)],
            ownerUserID: env.userID,
            mergePolicy: .preserveLocalChanges
        )
        await waitUntil { env.viewModel.record(for: memoryID) != nil }
        #expect(env.viewModel.record(for: memoryID)?.snapshot.title == "From my partner")

        try await env.memoryStore.saveRemote(
            [row(deletedAt: Date(timeIntervalSince1970: 200), revision: 2)],
            ownerUserID: env.userID,
            mergePolicy: .preserveLocalChanges
        )
        await waitUntil { env.viewModel.record(for: memoryID) == nil }
        #expect(env.viewModel.record(for: memoryID) == nil)
        observer.cancel()
    }

    @Test func observeStoreChangesIgnoresAnotherUsersWrites() async throws {
        let env = makeEnvironment()
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        let observer = Task { await env.viewModel.observeStoreChanges() }
        let otherUserID = UUID()
        let memoryID = UUID()

        try await env.memoryStore.saveRemote(
            [.fixture(
                ownerUserID: otherUserID,
                memoryID: memoryID,
                coupleID: env.coupleID,
                title: "Not mine",
                syncUpdatedAt: Date(timeIntervalSince1970: 100)
            )],
            ownerUserID: otherUserID,
            mergePolicy: .preserveLocalChanges
        )
        try? await Task.sleep(for: .milliseconds(50))

        #expect(env.viewModel.timeline.isEmpty)
        observer.cancel()
    }

    // MARK: - New memory draft

    @Test func draftIsSavedPerUserAndRestoredWhenTheSessionReloads() async {
        let store = makeIsolatedMemoryDraftStore()
        let first = makeEnvironment(draftStore: store)
        await first.viewModel.configure(currentUserID: first.userID, coupleID: first.coupleID)
        first.viewModel.updateDraft(MemoryDraft(title: "Lake", note: "Cold water"))
        first.viewModel.flushDraft()

        // A new view model stands in for the tab being torn down and rebuilt.
        let second = makeEnvironment(draftStore: store)
        #expect(second.viewModel.draft.isEmpty)
        await second.viewModel.configure(currentUserID: first.userID, coupleID: first.coupleID)

        #expect(second.viewModel.draft.title == "Lake")
        #expect(second.viewModel.draft.note == "Cold water")
    }

    @Test func draftDoesNotLeakToAnotherUser() async {
        let store = makeIsolatedMemoryDraftStore()
        let env = makeEnvironment(draftStore: store)
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        env.viewModel.updateDraft(MemoryDraft(title: "Private", note: "Mine"))

        await env.viewModel.configure(currentUserID: UUID(), coupleID: env.coupleID)
        #expect(env.viewModel.draft.isEmpty)

        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        #expect(env.viewModel.draft.title == "Private")
    }

    @Test func savingTheMemoryClearsTheSavedDraft() async throws {
        let store = makeIsolatedMemoryDraftStore()
        let env = makeEnvironment(draftStore: store)
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        env.viewModel.updateDraft(MemoryDraft(title: "Trip", note: "Great"))
        env.viewModel.flushDraft()
        #expect(try store.draft(for: env.userID) != nil)

        let saved = await env.viewModel.createMemory(title: "Trip", date: "2026-06-30", note: "Great", media: [])

        #expect(saved)
        #expect(env.viewModel.draft.isEmpty)
        #expect(try store.draft(for: env.userID) == nil)
    }

    @Test func aFailedSaveKeepsTheSavedDraft() async throws {
        let store = makeIsolatedMemoryDraftStore()
        let env = makeEnvironment(draftStore: store)
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        env.viewModel.updateDraft(MemoryDraft(
            title: "Trip", media: MemoryDraftMedia.photos([makeMemoryTestImageData(color: .systemPink)])
        ))

        let saved = await env.viewModel.createMemory(
            title: "Trip",
            date: "2026-06-30",
            note: "",
            // A photo that cannot be read stops the save.
            media: MemoryDraftMedia.photos([Data([0, 1, 2])])
        )

        #expect(!saved)
        #expect(try store.draft(for: env.userID)?.title == "Trip")
        #expect(try store.draft(for: env.userID)?.media.count == 1)
    }

    @Test func typingWaitsForAPauseBeforeSavingButPhotosSaveAtOnce() async throws {
        let store = makeIsolatedMemoryDraftStore()
        let env = makeEnvironment(draftStore: store)
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)

        env.viewModel.updateDraft(MemoryDraft(title: "Trip"))
        #expect(try store.draft(for: env.userID) == nil)
        #expect(env.viewModel.draft.title == "Trip")

        env.viewModel.flushDraft()
        #expect(try store.draft(for: env.userID)?.title == "Trip")

        var withPhoto = env.viewModel.draft
        withPhoto.media = [MemoryDraftMedia(content: .photo(makeMemoryTestImageData(color: .systemPink)))]
        env.viewModel.updateDraft(withPhoto)
        #expect(try store.draft(for: env.userID)?.media.count == 1)
    }

    @Test func discardingTheDraftClearsTheSavedCopy() async throws {
        let store = makeIsolatedMemoryDraftStore()
        let env = makeEnvironment(draftStore: store)
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        env.viewModel.updateDraft(MemoryDraft(title: "Trip", note: "Great"))
        env.viewModel.flushDraft()

        env.viewModel.updateDraft(MemoryDraft())

        #expect(try store.draft(for: env.userID) == nil)
    }

    @Test func aPhotoFromTheCameraNeverReplacesTheDraftOrGetsLost() async throws {
        let store = makeIsolatedMemoryDraftStore()
        let env = makeEnvironment(draftStore: store)
        await env.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)
        env.viewModel.updateDraft(MemoryDraft(title: "Trip", note: "Great"))
        env.viewModel.flushDraft()
        let photo = makeMemoryTestImageData(color: .systemPink)

        env.viewModel.startCameraDraft(photo: photo)
        let camera = env.viewModel.cameraDraft
        #expect(await env.viewModel.createMemory(
            title: "Sunset", date: "2026-06-30", note: "", media: camera.media, from: .camera
        ))
        #expect(try store.draft(for: env.userID)?.title == "Trip")
        #expect(try store.draft(.camera, for: env.userID) == nil)

        // Paeonia closes before the next photo is saved.
        env.viewModel.startCameraDraft(photo: photo)
        var titled = env.viewModel.cameraDraft
        titled.title = "Harbor"
        env.viewModel.updateCameraDraft(titled)
        env.viewModel.flushDraft()
        let relaunched = makeEnvironment(draftStore: store)
        await relaunched.viewModel.configure(currentUserID: env.userID, coupleID: env.coupleID)

        #expect(relaunched.viewModel.draft.title == "Trip")
        #expect(relaunched.viewModel.draft.note == "Great\n\nHarbor")
        #expect(relaunched.viewModel.draft.media.compactMap(\.photoData) == [photo])
        #expect(try store.draft(.camera, for: env.userID) == nil)
    }

    // MARK: - Environment

    private func makeEnvironment(draftStore: (any MemoryDraftStoring)? = nil) -> MemoriesTestEnvironment {
        makeMemoriesTestEnvironment(
            imageProvider: nil,
            photoSaver: MemoryTestPhotoSaver(),
            draftStore: draftStore
        )
    }
}
