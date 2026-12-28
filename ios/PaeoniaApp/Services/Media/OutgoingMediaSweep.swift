import Darwin
import Foundation

/// Deletes chat GIFs and videos and memory and story videos waiting to be sent that nothing
/// names any more, and videos left half prepared. A file can lose its last reference without
/// being deleted, such as when the app quits between preparing a video and saving the draft
/// that names it, or while a memory form held picks.
///
/// A file stays when a queued send, memory save or story post, a refused story post kept to try
/// again, a chat message still sending or failed, or a saved chat or memory draft names it, and
/// when it changed after this app process started, because something open now may name it.
/// When any of those can't be read, such as while the phone is locked, nothing is deleted and the
/// next launch tries again.
/// Runs once per launch, for the signed-in account. Signing out clears the whole folder, so
/// another account's sends and messages name nothing here.
nonisolated enum OutgoingMediaSweep {
    nonisolated struct Files: Sendable {
        let chat: URL
        let memories: URL
        let temporary: URL
        let uploads: EncryptedMediaUploadStore
        let encryption: PaeoniaEncryption
        let processStart: Date
    }

    struct Retained {
        var chat = Set<String>()
        var memories = Set<String>()
        var refusedReservation: UUID?
    }

    @MainActor
    static func run(
        ownerUserID: UUID,
        pendingOperationStore: any PendingSyncOperationPersisting =
            SwiftDataPendingSyncOperationRepository(container: PaeoniaLocalStore.shared.container),
        chatCache: any ThreadChatCaching = FileThreadChatCache.shared,
        chatDrafts: FileThreadChatAttachmentDraftStore = .shared,
        memoryDrafts: LocalMemoryDraftStore = .shared,
        storiesCache: any StoriesCaching = FileStoriesCache.shared
    ) async {
        guard let processStart = processStartDate() else { return }
        let token = LocalPrivacyWriteGuard.shared.token(ownerUserID: ownerUserID)
        let files = Files(
            chat: ThreadChatMediaFiles.directory, memories: MemoryDraftMedia.videoDirectoryURL(),
            temporary: VideoPreparation.workingDirectoryURL(), uploads: .shared, encryption: .shared,
            processStart: processStart
        )
        await sweep(files, ownerUserID: ownerUserID, token: token, pending: pendingOperationStore) {
            await retained(
                ownerUserID: ownerUserID, chatCache: chatCache, chatDrafts: chatDrafts, memoryDrafts: memoryDrafts,
                storiesCache: storiesCache
            )
        }
    }

    /// The files that drafts, unsent messages and a refused story still need. Nil when one of them
    /// can't be read now, such as while the phone is locked.
    @MainActor
    static func retained(
        ownerUserID: UUID, chatCache: any ThreadChatCaching, chatDrafts: FileThreadChatAttachmentDraftStore,
        memoryDrafts: LocalMemoryDraftStore, storiesCache: any StoriesCaching
    ) async -> Retained? {
        guard let chat = try? chatDrafts.fileNamesInAllDrafts(),
              let memories = try? memoryDrafts.videoFileNamesInAllDrafts(),
              let unsent = try? await chatCache.unsentMessagesForCleanup(ownerUserID: ownerUserID),
              let stories = try? await storiesCache.savedSnapshot(ownerUserID: ownerUserID)
        else { return nil }
        var kept = Retained(chat: chat, memories: memories)
        kept.chat.formUnion(
            unsent.flatMap { $0.attachments ?? [] }.compactMap { $0.localFileURL?.lastPathComponent }
        )
        if let refused = stories.refusedPost {
            kept.memories.formUnion(refused.upload.fileURLs.map(\.lastPathComponent))
            kept.refusedReservation = refused.upload.reserveOperation.id
        }
        return kept
    }

    @concurrent
    static func sweep(
        _ files: Files, ownerUserID: UUID, token: LocalPrivacyWriteGuard.Token,
        pending: any PendingSyncOperationPersisting, drafts: @MainActor @Sendable () async -> Retained?
    ) async {
        guard LocalPrivacyWriteGuard.shared.isCurrent(token) else { return }
        let candidates = await files.uploads.sweepCandidates(
            owner: ownerUserID, before: files.processStart.addingTimeInterval(-86_400)
        )
        var uploads = EncryptedUploadSweep(candidates)
        // A save can move a file from a draft to the queue while these reads suspend, and a refusal
        // can move one from the queue to a draft. The drafts are read before the queue and again
        // after it, so one of the reads finds the file either way.
        guard let before = await drafts(),
              let waiting = await queued(ownerUserID: ownerUserID, in: pending, keeping: &uploads),
              let after = await drafts() else { return }
        let reads = [before, waiting, after]
        for reservation in reads.compactMap(\.refusedReservation) { uploads.keep(reservation: reservation) }
        let chat = Set(reads.flatMap(\.chat))
        let memories = Set(reads.flatMap(\.memories))
        guard !Task.isCancelled, LocalPrivacyWriteGuard.shared.isCurrent(token) else { return }
        await deleteFiles(in: files.chat, except: chat, changedBefore: files.processStart, token: token)
        await deleteFiles(in: files.memories, except: memories, changedBefore: files.processStart, token: token)
        await deleteFiles(in: files.temporary, except: [], changedBefore: files.processStart, token: token)
        await uploads.finish(owner: ownerUserID, pending: pending, files: files, token: token)
    }

    /// The files that waiting sends, memory saves and story posts need. Nil when one of them can't
    /// be read now.
    private static func queued(
        ownerUserID: UUID, in pending: any PendingSyncOperationPersisting, keeping uploads: inout EncryptedUploadSweep
    ) async -> Retained? {
        var kept = Retained()
        for kind in [SyncPendingOperationKind.createChatThreadWithMessage, .sendThreadMessage] {
            guard let operations = try? await pending.operationsForMediaRetention(ownerUserID: ownerUserID, kind: kind),
                  let names = try? operations.flatMap({ try attachmentFileNames(in: $0, of: kind) })
            else { return nil }
            uploads.keepQueued(operations)
            kept.chat.formUnion(names)
        }
        for kind in [SyncPendingOperationKind.createMemory, .attachMemoryMedia, .postStory] {
            guard let operations = try? await pending.operationsForMediaRetention(ownerUserID: ownerUserID, kind: kind),
                  let media = try? operations.flatMap(MemoryQueuedUploads.readUploads(in:))
            else { return nil }
            uploads.keepQueued(operations)
            kept.memories.formUnion(media.flatMap(\.fileURLs).map(\.lastPathComponent))
        }
        // The next run of the queue may still send these (`sendPhotosLeftBehind`).
        guard let leftBehind = try? await MemoryPendingOperationRefresh.endedByJoin(
            .attachMemoryMedia, owner: ownerUserID, in: pending
        ) else { return nil }
        kept.memories.formUnion(
            leftBehind.flatMap(MemoryQueuedUploads.uploads(in:)).flatMap(\.fileURLs).map(\.lastPathComponent)
        )
        return kept
    }

    /// Throws when the message can't be read, since it may name any file.
    private static func attachmentFileNames(
        in operation: PendingSyncOperationSnapshot,
        of kind: SyncPendingOperationKind
    ) throws -> [String] {
        guard let data = operation.requestData else { throw CocoaError(.fileReadCorruptFile) }
        let decoder = JSONDecoder()
        let attachments = kind == .sendThreadMessage
            ? try decoder.decode(SendChatMessagePayload.self, from: data).attachments
            : try decoder.decode(CreateChatThreadPayload.self, from: data).attachments
        return (attachments?.pendingAttachments ?? []).compactMap { $0.localFileURL?.lastPathComponent }
    }

    @concurrent
    private nonisolated static func deleteFiles(
        in directory: URL,
        except kept: Set<String>,
        changedBefore date: Date,
        token: LocalPrivacyWriteGuard.Token
    ) async {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for file in files where !kept.contains(file.lastPathComponent) {
            guard !Task.isCancelled, LocalPrivacyWriteGuard.shared.isCurrent(token) else { return }
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey])
            guard let changed = values?.contentModificationDate, changed < date
            else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private nonisolated static func processStartDate() -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }
}

/// Keeps the exact ciphertext a retry will look for. When a queue cannot be read, defer
/// cleanup until the next launch rather than guessing which sends it may contain.
private nonisolated struct EncryptedUploadSweep {
    private var unused: [MediaFileIdentity]

    init(_ candidates: [MediaFileIdentity]) {
        unused = candidates
    }

    mutating func keep(reservation: UUID) {
        unused.removeAll { $0.reserveOperationID == reservation }
    }

    mutating func keepQueued(_ operations: [PendingSyncOperationSnapshot]) {
        guard !unused.isEmpty else { return }
        for operation in operations {
            guard let request = operation.requestData else {
                unused.removeAll()
                return
            }
            // Every queued upload encodes its reserve operation's UUID in the JSON payload.
            // Scanning the bounded candidate list avoids decoding all attachment bytes a second time.
            unused.removeAll { item in
                let id = item.reserveOperationID
                return operation.operation.id == id || request.contains(Data(id.uuidString.utf8)) ||
                    request.contains(Data(id.encryptionID.utf8))
            }
        }
    }

    mutating func finish(
        owner: UUID, pending: any PendingSyncOperationPersisting, files: OutgoingMediaSweep.Files,
        token: LocalPrivacyWriteGuard.Token
    ) async {
        guard !unused.isEmpty, let identity = try? files.encryption.requireIdentity(),
              identity.userID == owner else { return }
        let queues: [(SyncPendingOperationKind, Set<String>)] = [
            (.submitDailyAnswer, ["daily_answer_media", "voice_note"]),
            (.submitGameDrawing, ["game_drawing_payload"]),
            (.guessMySpotSend, ["guess_my_spot_photo"]),
            (.exquisiteCorpseSubmitPart, ["exquisite_corpse_strip", "exquisite_corpse_drawing"])
        ]
        for (kind, purposes) in queues where unused.contains(where: { purposes.contains($0.purpose) }) {
            guard let operations = try? await pending.operationsForMediaRetention(ownerUserID: owner, kind: kind)
            else { return }
            keepQueued(operations)
        }
        if unused.contains(where: { $0.purpose == "letter_image" }) {
            do {
                let draft = try await FileMailCache.shared.storedDraft(ownerUserID: owner).draft
                if let reservation = draft?.pendingSend?.operations.reserve.id { keep(reservation: reservation) }
            } catch {
                // The letter waiting to be sent may need any of them.
                unused.removeAll { $0.purpose == "letter_image" }
            }
        }
        if unused.contains(where: { $0.purpose == "widget_drawing_payload" }) { keepPendingWidget() }
        guard !Task.isCancelled, LocalPrivacyWriteGuard.shared.isCurrent(token),
              (try? files.encryption.requireIdentity()) == identity else { return }
        await files.uploads.discardAbandoned(unused)
    }

    private mutating func keepPendingWidget() {
        guard WidgetPendingUploadStore.shared.hasPending else { return }
        guard let marker = WidgetPendingUploadStore.shared.pendingSnapshot else {
            // A locked projection leaves us unable to distinguish the current drawing from an abandoned one.
            unused.removeAll { $0.purpose == "widget_drawing_payload" }
            return
        }
        if let progress = marker.progress { keep(reservation: progress.reserveOperation.id) }
    }
}
