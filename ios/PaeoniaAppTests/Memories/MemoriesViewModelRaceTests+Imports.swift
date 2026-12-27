import Foundation
import Testing
@testable import PaeoniaApp

/// A video from iCloud can load long after the person left the form that picked it.
extension MemoriesViewModelRaceTests {
    @Test func aVideoThatLoadsLateNeverJoinsTheDraftAfterTheOneItWasPickedFor() async throws {
        let env = makeImporter()
        let model = env.viewModel
        await model.configure(currentUserID: env.userID, coupleID: env.coupleID)
        let video = try makePickedVideo()
        model.updateDraft(MemoryDraft(title: "Trip"))
        let land = model.importMedia(1)
        // Cancel and keep, open it again and delete it, then start another.
        model.saveDraftNow()
        model.discardDraft()
        model.updateDraft(MemoryDraft(title: "Birthday"))
        #expect(model.loadingMediaCount == 0)

        #expect(!land([video.item]))

        #expect(model.draft.title == "Birthday")
        #expect(model.draft.media.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: video.url.path))
    }

    @Test func aVideoThatLoadsLateNeverJoinsTheDraftAfterASavedMemory() async throws {
        let env = makeImporter()
        let model = env.viewModel
        await model.configure(currentUserID: env.userID, coupleID: env.coupleID)
        let video = try makePickedVideo()
        model.updateDraft(MemoryDraft(title: "Trip", note: "Great"))
        let land = model.importMedia(1)
        #expect(await model.createMemory(title: "Trip", date: "2026-06-30", note: "Great", media: []))

        #expect(!land([video.item]))
        #expect(model.draft.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: video.url.path))
    }

    /// The tabs can be torn down and built again meanwhile, such as while a subscription lapses.
    @Test func aVideoPickedBeforeTheTabWasBuiltAgainNeverReplacesTheNextDraft() async throws {
        let store = makeIsolatedMemoryDraftStore()
        let env = makeImporter(store)
        let before = env.viewModel
        await before.configure(currentUserID: env.userID, coupleID: env.coupleID)
        let video = try makePickedVideo()
        before.updateDraft(MemoryDraft(title: "Trip"))
        before.flushDraft()
        let land = before.importMedia(1)
        let after = makeImporter(store).viewModel
        await after.configure(currentUserID: env.userID, coupleID: env.coupleID)
        after.discardDraft()
        after.updateDraft(MemoryDraft(title: "Birthday"))
        after.flushDraft()

        #expect(!land([video.item]))

        let saved = try #require(try store.draft(for: env.userID))
        #expect(saved.title == "Birthday")
        #expect(saved.media.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: video.url.path))
    }

    @Test func aVideoThatLoadsAfterItsDraftWasKeptJoinsThatDraft() async throws {
        let store = makeIsolatedMemoryDraftStore()
        let env = makeImporter(store)
        let model = env.viewModel
        await model.configure(currentUserID: env.userID, coupleID: env.coupleID)
        let video = try makePickedVideo()
        defer { try? FileManager.default.removeItem(at: video.url) }
        let land = model.importMedia(1)
        // The person goes on writing in the empty draft they picked it for, and leaves it for later.
        var draft = model.draft
        draft.title = "Trip"
        model.updateDraft(draft)
        model.saveDraftNow()
        // Opening it again shows that something still loads, so Save waits for it.
        #expect(model.loadingMediaCount == 1)

        #expect(land([video.item]))
        #expect(model.loadingMediaCount == 0)
        #expect(model.draft.media == [video.item])
        let saved = try store.draft(for: env.userID)
        #expect(saved?.media.map(\.video?.fileURL) == [video.url])
    }

    private func makeImporter(
        _ store: LocalMemoryDraftStore = makeIsolatedMemoryDraftStore()
    ) -> MemoriesTestEnvironment {
        makeMemoriesTestEnvironment(imageProvider: nil, photoSaver: MemoryTestPhotoSaver(), draftStore: store)
    }

    private func makePickedVideo() throws -> (item: MemoryDraftMedia, url: URL) {
        let directory = MemoryDraftMedia.videoDirectoryURL()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(UUID().uuidString).mp4")
        try Data([7, 7]).write(to: url)
        let video = PreparedVideo(fileURL: url, width: 720, height: 1_280, durationMs: 4_000, byteSize: 2)
        return (MemoryDraftMedia(content: .video(video)), url)
    }
}
