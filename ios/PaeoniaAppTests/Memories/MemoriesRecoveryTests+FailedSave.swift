import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// "Couldn't save memory" means that nothing was saved and nothing will be sent.
extension MemoriesRecoveryTests {
    @Test(arguments: MemoryDraftSlot.allCases)
    func aMemoryDeletedAfterAFailedSaveIsNeverSent(from slot: MemoryDraftSlot) async throws {
        let env = makeFailingSave()
        await env.model.configure(currentUserID: env.userID, coupleID: env.coupleID)
        await env.records.failWrites(true)

        #expect(await !save(in: env, from: slot))
        #expect(env.model.notice == .createFailed)
        switch slot {
        case .form: env.model.discardDraft()
        case .camera: env.model.discardCameraDraft()
        }

        #expect(try await queuedMemories(in: env).isEmpty)
    }

    @Test(arguments: MemoryDraftSlot.allCases, [false, true])
    func savingAgainAfterAFailedSaveSendsOneMemory(from slot: MemoryDraftSlot, afterARestart: Bool) async throws {
        var env = makeFailingSave()
        await env.model.configure(currentUserID: env.userID, coupleID: env.coupleID)
        await env.records.failWrites(true)
        #expect(await !save(in: env, from: slot))
        await env.records.failWrites(false)

        if afterARestart {
            env.model.flushDraft()
            env = env.reopened()
            await env.model.configure(currentUserID: env.userID, coupleID: env.coupleID)
            // The camera's photo waits in the ordinary draft by then.
            #expect(env.model.draft.media.count == 1)
            #expect(await save(in: env, from: .form))
        } else {
            #expect(await save(in: env, from: slot))
        }

        let queued = try await queuedMemories(in: env)
        #expect(queued.count == 1)
        #expect(env.model.timeline.flatMap(\.memories).map(\.pendingOperationID) == queued.map(\.operation.id))
    }

    /// The app's own store. A copy this phone can't open refuses the write, as in
    /// `MemoryHistoryCacheTests`, after the send request was accepted.
    @Test func theMemoryAndItsSendRequestAreSavedTogetherOrNotAtAll() async throws {
        let container = try PaeoniaLocalStore(inMemory: true).container
        let records = SwiftDataMemoryRecordRepository(container: container, mediaCache: nil)
        let pending = SwiftDataPendingSyncOperationRepository(container: container)
        let service = MemoryDataService(memoryStore: records, pendingOperationStore: pending)
        let owner = UUID()
        let couple = UUID()
        let refused = UUID()
        try await records.saveRemote([.fixture(
            ownerUserID: owner, memoryID: refused, coupleID: couple, title: nil,
            syncUpdatedAt: Date(timeIntervalSince1970: 200)
        )], ownerUserID: owner)
        let model = MemoriesViewModel(
            memoryService: service, operationProvider: MemoryTestOperationProvider(),
            mediaImageCache: nil, imageProvider: nil, draftStore: makeIsolatedMemoryDraftStore()
        )
        await model.configure(currentUserID: owner, coupleID: couple)

        #expect(await !model.createMemory(
            memoryID: refused, title: "Lake", date: "2026-06-30", note: "Cold water", media: []
        ))
        #expect(try await pending.inFlightOperations(ownerUserID: owner, kind: .createMemory).isEmpty)

        #expect(await model.createMemory(title: "Lake", date: "2026-06-30", note: "Cold water", media: []))
        let queued = try await pending.inFlightOperations(ownerUserID: owner, kind: .createMemory)
        #expect(queued.count == 1)
        let saved = try await records.load(ownerUserID: owner).filter { $0.snapshot.memoryID != refused }
        #expect(saved.map(\.pendingOperationID) == queued.map(\.operation.id))
    }

    /// The call says whether its photo was saved. One that waits to be sent was.
    @Test func aCallPhotoThatWillBeSentIsNotReportedAsLost() async throws {
        let env = makeFailingSave()
        await env.model.configure(currentUserID: env.userID, coupleID: env.coupleID)
        let callID = UUID()
        let photo = makeMemoryTestImageData(color: .systemTeal)
        let memoryID = try #require(await env.model.keepCallPhoto(photo, motion: nil, callID: callID))
        let clip = PreparedVideo(
            fileURL: .temporaryDirectory.appending(path: "\(UUID().uuidString).mp4"),
            width: 720, height: 410, durationMs: 3_000, byteSize: 2
        )
        try Data([7, 7]).write(to: clip.fileURL)
        await env.records.failWrites(true)

        let saved = await env.model.keepCallPhoto(photo, motion: clip, callID: callID)

        let attached = try await env.pending.inFlightOperations(ownerUserID: env.userID, kind: .attachMemoryMedia)
        let clips = attached.flatMap(MemoryQueuedUploads.uploads(in:)).flatMap(\.fileURLs)
        defer { for clip in clips { try? FileManager.default.removeItem(at: clip) } }
        #expect(saved == memoryID)
        #expect(clips.count == 1)
        #expect(clips.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    // MARK: - Environment

    private struct FailingSave {
        let model: MemoriesViewModel
        let records: FailingMemoryRecordStore
        let pending: InMemoryPendingSyncOperationRepository
        let drafts: LocalMemoryDraftStore
        var userID = UUID()
        var coupleID = UUID()

        /// The same phone after Paeonia was closed and opened again.
        @MainActor
        func reopened() -> Self {
            var next = MemoriesRecoveryTests.makeFailingSave(records: records, pending: pending, drafts: drafts)
            next.userID = userID
            next.coupleID = coupleID
            return next
        }
    }

    private func makeFailingSave() -> FailingSave {
        Self.makeFailingSave(
            records: FailingMemoryRecordStore(), pending: InMemoryPendingSyncOperationRepository(),
            drafts: makeIsolatedMemoryDraftStore()
        )
    }

    private static func makeFailingSave(
        records: FailingMemoryRecordStore, pending: InMemoryPendingSyncOperationRepository,
        drafts: LocalMemoryDraftStore
    ) -> FailingSave {
        FailingSave(
            model: MemoriesViewModel(
                memoryService: MemoryDataService(memoryStore: records, pendingOperationStore: pending),
                operationProvider: MemoryTestOperationProvider(), mediaImageCache: nil, imageProvider: nil,
                draftStore: drafts
            ),
            records: records, pending: pending, drafts: drafts
        )
    }

    /// Presses Save in the form for `slot`, which holds one photo.
    private func save(in env: FailingSave, from slot: MemoryDraftSlot) async -> Bool {
        let photo = makeMemoryTestImageData(color: .systemPink)
        switch slot {
        case .form where env.model.draft.isEmpty:
            env.model.updateDraft(MemoryDraft(title: "Lake", media: MemoryDraftMedia.photos([photo])))
        case .camera where env.model.cameraDraft.isEmpty:
            env.model.startCameraDraft(photo: photo)
        default: break
        }
        return await env.model.createMemory(
            title: "Lake", date: "2026-06-30", note: "",
            media: slot == .form ? env.model.draft.media : env.model.cameraDraft.media, from: slot
        )
    }

    private func queuedMemories(in env: FailingSave) async throws -> [PendingSyncOperationSnapshot] {
        try await env.pending.inFlightOperations(ownerUserID: env.userID, kind: .createMemory)
    }
}
