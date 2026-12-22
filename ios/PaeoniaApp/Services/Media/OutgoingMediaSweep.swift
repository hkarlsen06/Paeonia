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

    /// The files that drafts and unsent messages still need. Nil when the stories can't be read
    /// now, such as while the phone is locked.
    @MainActor
    static func retained(
        ownerUserID: UUID, chatCache: any ThreadChatCaching, chatDrafts: FileThreadChatAttachmentDraftStore,
        memoryDrafts: LocalMemoryDraftStore, storiesCache: any StoriesCaching
    ) async -> Retained? {
        var kept = Retained(
            chat: chatDrafts.fileNamesInAllDrafts(), memories: memoryDrafts.videoFileNamesInAllDrafts()
        )
        kept.chat.formUnion(
            await chatCache.unsentMessages(ownerUserID: ownerUserID)
                .flatMap { $0.attachments ?? [] }
                .compactMap { $0.localFileURL?.lastPathComponent }
        )
        guard let stories = try? await storiesCache.savedSnapshot(ownerUserID: ownerUserID) else { return nil }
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
        var kept = Retained()
        for kind in [SyncPendingOperationKind.createChatThreadWithMessage, .sendThreadMessage] {
            guard let operations = try? await pending.operationsForMediaRetention(ownerUserID: ownerUserID, kind: kind)
            else { return }
            uploads.keepQueued(operations)
            kept.chat.formUnion(operations.flatMap { attachmentFileNames(in: $0, of: kind) })
        }
        for kind in [SyncPendingOperationKind.createMemory, .attachMemoryMedia, .postStory] {
            guard let operations = try? await pending.operationsForMediaRetention(ownerUserID: ownerUserID, kind: kind)
            else { return }
            uploads.keepQueued(operations)
            kept.memories.formUnion(
                operations.flatMap(MemoryQueuedUploads.uploads(in:)).flatMap(\.fileURLs).map(\.lastPathComponent)
            )
        }
        // A refusal can move a file from the queue to a draft while these reads suspend.
        // Read the destination last so the file is always covered by at least one snapshot.
        // The next launch sweeps when one of them can't be read now.
        guard let saved = await drafts() else { return }
        if let reservation = saved.refusedReservation { uploads.keep(reservation: reservation) }
        kept.chat.formUnion(saved.chat)
        kept.memories.formUnion(saved.memories)
        guard !Task.isCancelled, LocalPrivacyWriteGuard.shared.isCurrent(token) else { return }
        await deleteFiles(in: files.chat, except: kept.chat, changedBefore: files.processStart, token: token)
        await deleteFiles(in: files.memories, except: kept.memories, changedBefore: files.processStart, token: token)
        await deleteFiles(in: files.temporary, except: [], changedBefore: files.processStart, token: token)
        await uploads.finish(owner: ownerUserID, pending: pending, files: files, token: token)
    }

    private static func attachmentFileNames(
        in operation: PendingSyncOperationSnapshot,
        of kind: SyncPendingOperationKind
    ) -> [String] {
        guard let data = operation.requestData else { return [] }
        let decoder = JSONDecoder()
        let attachments = kind == .sendThreadMessage
            ? (try? decoder.decode(SendChatMessagePayload.self, from: data))?.attachments
            : (try? decoder.decode(CreateChatThreadPayload.self, from: data))?.attachments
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
