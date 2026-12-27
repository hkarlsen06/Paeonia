import Foundation
import Testing
@testable import PaeoniaApp

/// A file goes only when every draft and queue that could name it has been read.
extension OutgoingMediaSweepTests {
    enum Unreadable: CaseIterable {
        case chatDraft, memoryDraft, cameraPhoto, queuedChat, queuedMemory, queuedStory, unsentChat
    }

    @Test(arguments: Unreadable.allCases)
    func aSweepThatCannotReadWhatNamesAVideoDeletesNothing(_ unreadable: Unreadable) async throws {
        let stage = try CleanupStage()
        defer { stage.remove() }
        try await stage.makeUnreadable(unreadable)

        await stage.sweep()
        #expect(stage.hasChatVideo)
        #expect(stage.hasMemoryVideo)
    }

    /// The person presses Save while the cleanup reads. The queue was read before the save, and
    /// the drafts after it.
    @Test func aVideoThatMovesFromItsDraftToTheQueueMeanwhileIsKept() async throws {
        let stage = try CleanupStage()
        defer { stage.remove() }
        try stage.memoryDrafts.setDraft(MemoryDraft(title: "Trip", media: [stage.memoryItem]), for: stage.owner)
        let queue = HookedPendingStore()

        await stage.sweep(queue: queue) {
            if await queue.isReadForCleanup { stage.memoryDrafts.clearDraft(.form, for: stage.owner) }
        }

        #expect(try stage.memoryDrafts.draft(for: stage.owner) == nil)
        #expect(stage.hasMemoryVideo)
        #expect(!stage.hasChatVideo)
    }

    @Test func aSweepThatReadEverythingDeletesWhatNothingNames() async throws {
        let stage = try CleanupStage()
        defer { stage.remove() }

        await stage.sweep()

        #expect(!stage.hasChatVideo)
        #expect(!stage.hasMemoryVideo)
    }
}

/// One video in each outgoing folder and every store that can name them, all of one phone's own.
@MainActor
private struct CleanupStage {
    let owner = UUID()
    let memoryDrafts: LocalMemoryDraftStore
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private let suite = "MediaCleanup-\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let pending = InMemoryPendingSyncOperationRepository()
    private let chatVideo: URL
    private let memoryVideo: URL

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        memoryDrafts = LocalMemoryDraftStore(defaults: defaults, directoryURL: root.appending(path: "memory drafts"))
        chatVideo = root.appending(path: "chat/video.mp4")
        // A memory draft opens its video in the app's own folder.
        memoryVideo = MemoryDraftMedia.videoDirectoryURL().appending(path: "\(UUID().uuidString).mp4")
        for video in [chatVideo, memoryVideo] {
            try FileManager.default.createDirectory(
                at: video.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data("a video".utf8).write(to: video)
        }
        try FileManager.default.createDirectory(at: root.appending(path: "memories"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: memoryVideo, to: sweptMemoryVideo)
    }

    var hasChatVideo: Bool { FileManager.default.fileExists(atPath: chatVideo.path) }
    var hasMemoryVideo: Bool { FileManager.default.fileExists(atPath: sweptMemoryVideo.path) }
    private var sweptMemoryVideo: URL { root.appending(path: "memories/\(memoryVideo.lastPathComponent)") }

    var memoryItem: MemoryDraftMedia {
        MemoryDraftMedia(content: .video(PreparedVideo(
            fileURL: memoryVideo, width: 720, height: 960, durationMs: 2_000, byteSize: 7
        )))
    }

    private var chatAttachment: ThreadChatAttachment {
        ThreadChatAttachment(kind: .video, local: .file(name: chatVideo.lastPathComponent), width: 32, height: 24)
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: memoryVideo)
        try? FileManager.default.removeItem(at: root)
    }

    func makeUnreadable(_ source: OutgoingMediaSweepTests.Unreadable) async throws {
        switch source {
        case .chatDraft:
            let drafts = FileThreadChatAttachmentDraftStore(directory: root.appending(path: "chat drafts"))
            let key = ThreadChatAttachmentDraftKey(ownerUserID: owner, coupleID: UUID(), subject: .couple)
            let writer = try #require(drafts.beginEditing(key, generation: drafts.generation))
            try drafts.save(
                ThreadChatAttachmentDraft(attachments: [chatAttachment], caption: ""), for: key,
                generation: drafts.generation, writerID: writer
            )
            try blockReading(root.appending(path: "chat drafts/\(key.directoryName)/draft.json"))
        case .memoryDraft, .cameraPhoto:
            let slot: MemoryDraftSlot = source == .cameraPhoto ? .camera : .form
            try memoryDrafts.setDraft(MemoryDraft(media: [memoryItem]), slot, for: owner)
            // As when the key that opens it can't be read.
            for key in defaults.dictionaryRepresentation().keys where key.contains(owner.uuidString) {
                defaults.set(Data([0]), forKey: key)
            }
        case .queuedChat: try await queueSomethingNewer(.sendThreadMessage)
        case .queuedMemory: try await queueSomethingNewer(.createMemory)
        case .queuedStory: try await queueSomethingNewer(.postStory)
        case .unsentChat:
            let operation = UUID()
            await FileThreadChatCache(directoryURL: root.appending(path: "chats")).append(ThreadChatMessage(
                id: operation, threadID: nil, subjectID: ThreadChatSubject.coupleChatID, senderUserID: owner,
                body: "", createdAt: Date(), clientOperationID: operation, delivery: .failed,
                attachments: [chatAttachment]
            ), ownerUserID: owner)
            let folder = root.appending(path: "chats/\(owner.uuidString.lowercased())")
            let subjects = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("subject-") }
            #expect(subjects.count == 1)
            for file in subjects { try blockReading(file) }
        }
    }

    /// What this build can't decode, such as a payload from a newer one that was replaced.
    private func queueSomethingNewer(_ kind: SyncPendingOperationKind) async throws {
        try await pending.enqueue(.init(
            ownerUserID: owner, operation: .init(clientID: UUID(), clientSequence: 1), operationKind: kind,
            idempotencyScope: "newer", requestData: Data(#"{"file":"video.mp4"}"#.utf8)
        ))
    }

    /// Nobody may read the file, as while the phone is locked.
    private func blockReading(_ file: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
    }

    func sweep(
        queue: (any PendingSyncOperationPersisting)? = nil,
        beforeDrafts: @escaping @MainActor @Sendable () async -> Void = {}
    ) async {
        let chats = FileThreadChatCache(directoryURL: root.appending(path: "chats"))
        let chatDrafts = FileThreadChatAttachmentDraftStore(directory: root.appending(path: "chat drafts"))
        let stories = FileStoriesCache(directoryURL: root.appending(path: "stories"), mediaCache: nil)
        await OutgoingMediaSweep.sweep(
            OutgoingMediaSweep.Files(
                chat: root.appending(path: "chat"), memories: root.appending(path: "memories"),
                temporary: root.appending(path: "work"),
                uploads: EncryptedMediaUploadStore(directory: root.appending(path: "sealed")),
                encryption: .inMemory(), processStart: .distantFuture
            ),
            ownerUserID: owner, token: LocalPrivacyWriteGuard.shared.token(ownerUserID: owner),
            pending: queue ?? pending
        ) { [owner, memoryDrafts] in
            await beforeDrafts()
            return await OutgoingMediaSweep.retained(
                ownerUserID: owner, chatCache: chats, chatDrafts: chatDrafts, memoryDrafts: memoryDrafts,
                storiesCache: stories
            )
        }
    }
}
