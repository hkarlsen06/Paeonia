import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// A save that is still under way when the couple ends, or when the person signs out, must not put
/// a photo back on the phone or in the send queue after they were emptied.
@MainActor
struct MemoriesPurgeTests {
    nonisolated static let endings: [LocalPrivacyPurgeScope] = [
        .relationshipContentPurged(clearAccessSnapshot: true), .departingUser,
    ]

    /// The moving part of a call photo takes almost two seconds after the shutter.
    @Test(arguments: endings)
    func aCallPhotoStillBeingMadeWhenItEndsIsNotSaved(_ ending: LocalPrivacyPurgeScope) async throws {
        let env = try await makeEnvironment()
        let clip = try makeClip()
        let keep = try #require(env.model.callPhotoKeeper(callID: UUID()))

        await env.purge(ending)

        #expect(await keep(photo, clip) == nil)
        try await expectNothingLeft(in: env)
        #expect(!FileManager.default.fileExists(atPath: clip.fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: outgoing(clip).path))
    }

    @Test(arguments: endings)
    func aCallPhotoStillBeingPreparedWhenItEndsIsNotSaved(_ ending: LocalPrivacyPurgeScope) async throws {
        let env = try await makeEnvironment()
        let clip = try makeClip()
        let keep = try #require(env.model.callPhotoKeeper(callID: UUID()))
        await env.images.whenAPhotoIsPrepared { await env.purge(ending) }

        #expect(await keep(photo, clip) == nil)
        try await expectNothingLeft(in: env)
        #expect(!FileManager.default.fileExists(atPath: outgoing(clip).path))
    }

    /// The photo of an ordinary goodbye saves after the call, and so does one taken as the
    /// subscription lapses. That hides what was downloaded and keeps what the person made.
    @Test func aCallPhotoOutlivesTheCallAndALapsedSubscription() async throws {
        let env = try await makeEnvironment()
        let keep = try #require(env.model.callPhotoKeeper(callID: UUID()))

        await env.purge(.relationshipAccessHidden)

        let memoryID = try #require(await keep(photo, nil))
        #expect(try await env.records.load(ownerUserID: env.userID).map(\.snapshot.memoryID) == [memoryID])
        #expect(try await env.queued(.createMemory).count == 1)
    }

    @Test func aCallPhotoIsNotSavedForTheNextCouple() async throws {
        let env = try await makeEnvironment()
        let keep = try #require(env.model.callPhotoKeeper(callID: UUID()))

        env.model.updateContext(coupleID: UUID())

        #expect(await keep(photo, nil) == nil)
        try await expectNothingLeft(in: env)
    }

    @Test(arguments: endings)
    func aMemoryStillBeingPreparedWhenItEndsIsNotSaved(_ ending: LocalPrivacyPurgeScope) async throws {
        let env = try await makeEnvironment()
        env.model.updateDraft(MemoryDraft(title: "Lake", media: MemoryDraftMedia.photos([photo])))
        await env.images.whenAPhotoIsPrepared { await env.purge(ending) }

        #expect(await !env.model.createMemory(
            title: "Lake", date: "2026-06-30", note: "", media: env.model.draft.media
        ))
        #expect(env.model.notice == nil)
        try await expectNothingLeft(in: env)
    }

    /// The form stays up for a moment after the cleanup.
    @Test(arguments: endings)
    func aMemoryFromBeforeItEndedIsNotSavedAfterwards(_ ending: LocalPrivacyPurgeScope) async throws {
        let env = try await makeEnvironment()
        env.model.startCameraDraft(photo: photo)
        let media = env.model.cameraDraft.media

        await env.purge(ending)

        #expect(await !env.model.createMemory(
            title: "Lake", date: "2026-06-30", note: "", media: media, from: .camera
        ))
        #expect(env.model.cameraDraft.isEmpty)
        try await expectNothingLeft(in: env)
    }

    /// The camera's form closes with the screen under it, after the cleanup, and a typed word is
    /// saved half a second late.
    @Test(arguments: endings)
    func whatWasBeingMadeWhenItEndedIsNotSavedAsADraft(_ ending: LocalPrivacyPurgeScope) async throws {
        let env = try await makeEnvironment()
        env.model.startCameraDraft(photo: photo)
        env.model.updateDraft(MemoryDraft(title: "Lake"))

        await env.purge(ending)
        env.model.keepCameraDraft()
        env.model.flushDraft()

        #expect(try env.drafts.draft(for: env.userID) == nil)
        #expect(try env.drafts.draft(.camera, for: env.userID) == nil)

        // What the person makes after it is theirs to keep.
        env.model.updateDraft(MemoryDraft(title: "On my own"))
        env.model.flushDraft()
        #expect(try env.drafts.draft(for: env.userID)?.title == "On my own")
    }

    // MARK: - Environment

    private let photo = makeMemoryTestImageData(color: .systemTeal)

    private struct Environment {
        let model: MemoriesViewModel
        let records: SwiftDataMemoryRecordRepository
        let pending: SwiftDataPendingSyncOperationRepository
        let drafts: LocalMemoryDraftStore
        let images: PreparedPhotoSignal
        let purger: LocalPrivacyPurgeService
        let userID: UUID

        func purge(_ scope: LocalPrivacyPurgeScope) async {
            await purger.purge(ownerUserID: userID, scope: scope)
        }

        func queued(_ kind: SyncPendingOperationKind) async throws -> [PendingSyncOperationSnapshot] {
            try await pending.inFlightOperations(ownerUserID: userID, kind: kind)
        }
    }

    private func makeEnvironment() async throws -> Environment {
        let container = try PaeoniaLocalStore(inMemory: true).container
        let records = SwiftDataMemoryRecordRepository(container: container, mediaCache: nil)
        let pending = SwiftDataPendingSyncOperationRepository(container: container)
        let drafts = makeIsolatedMemoryDraftStore()
        let images = PreparedPhotoSignal()
        let env = Environment(
            model: MemoriesViewModel(
                memoryService: MemoryDataService(memoryStore: records, pendingOperationStore: pending),
                operationProvider: MemoryTestOperationProvider(), mediaImageCache: images, imageProvider: nil,
                draftStore: drafts
            ),
            records: records, pending: pending, drafts: drafts, images: images,
            purger: LocalPrivacyPurgeService(
                recordStore: SwiftDataLocalPrivacyRecordStore(container: container),
                privateContentPurger: DraftPurger(drafts: drafts), entityIndex: FakeSpotlightIndex(),
                retryStore: InMemoryLocalPrivacyPurgeRetryStore(), automaticallyRetry: false
            ),
            userID: UUID()
        )
        await env.model.configure(currentUserID: env.userID, coupleID: UUID())
        return env
    }

    private func expectNothingLeft(in env: Environment) async throws {
        #expect(try await env.records.load(ownerUserID: env.userID, includeHidden: true).isEmpty)
        #expect(try await env.queued(.createMemory).isEmpty)
        #expect(try await env.queued(.attachMemoryMedia).isEmpty)
    }

    private func makeClip() throws -> PreparedVideo {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        try Data([7, 7]).write(to: fileURL)
        return PreparedVideo(fileURL: fileURL, width: 720, height: 410, durationMs: 3_000, byteSize: 2)
    }

    private func outgoing(_ clip: PreparedVideo) -> URL {
        MemoryDraftMedia.videoDirectoryURL().appendingPathComponent(clip.fileURL.lastPathComponent)
    }
}

/// Runs once, when a save has compressed its first photo and has not queued it yet.
private actor PreparedPhotoSignal: MemoryMediaImageCacheWriting {
    private var action: (@Sendable () async -> Void)?

    func whenAPhotoIsPrepared(_ action: @escaping @Sendable () async -> Void) { self.action = action }

    func cacheImageData(_: Data, for _: UUID, context _: MediaReadContext) async {
        let action = action
        self.action = nil
        await action?()
    }
}

/// What `LiveLocalPrivateContentPurger` does with the drafts, for this test's own store.
private struct DraftPurger: LocalPrivateContentPurging {
    let drafts: LocalMemoryDraftStore

    func purge(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) async {
        guard scope != .relationshipAccessHidden else { return }
        await drafts.clearDraft(for: ownerUserID)
    }

    func removePrivateFiles(_: LocalPrivateFileGroup, ownerUserID _: UUID, scope _: LocalPrivacyPurgeScope) {}
}
