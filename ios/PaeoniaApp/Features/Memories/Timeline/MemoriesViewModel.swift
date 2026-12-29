import Foundation
import Observation
#if DEBUG
import OSLog
#endif

enum MemoryDraftFailure: Equatable {
    case read
    case write
}

@Observable
final class MemoriesViewModel {
    let memoryService: any MemoryDataServicing
    let operationProvider: any SyncClientOperationProviding
    let mediaPreparation: MemoryMediaPreparation
    let mediaImageCache: (any MemoryMediaImageCacheWriting)?
    private let attachesMedia: Bool
    private let imageProvider: (any MemoryMediaImageProviding)?
    private let photoSaver: any PhotoLibrarySaving
    let draftStore: any MemoryDraftStoring
    /// Plays as a memory saved in this tab's own forms arrives on its screen.
    let moment = MemoryMoment()
    private var localChangeSyncHandler: (@MainActor @Sendable () async -> Void)?
    #if DEBUG
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "no.paeonia.app",
        category: "Memories"
    )
    #endif

    private(set) var currentUserID: UUID?
    private(set) var coupleID: UUID?
    /// Bumped by every load.
    private var loadGeneration = 0
    /// The newest load on screen. A slow read that finishes after a newer one (or after the user changed)
    /// can't put older memories back.
    private var shownGeneration = 0

    private(set) var timeline: [MemoryTimelineDay] = []
    private(set) var joinedMemoryIDs: [UUID: UUID] = [:]
    /// The memories with something the server refused, which stays on this phone until the person sends it
    /// again or deletes the memory.
    private(set) var notSentMemoryIDs: Set<UUID> = []
    /// Whether the first cached load has settled, so the empty state never flashes
    /// before we've read what's on the device.
    private(set) var hasLoadedOnce = false
    private(set) var loadFailure: PaeoniaFailure?
    var draftFailure: MemoryDraftFailure?
    var recoverableDraft: MemoryDraft?
    var hasDraft: Bool { !draft.isEmpty || draftFailure == .read || cameraCopy.isUnreadable }
    var draftNeedsSaving = false
    /// True while a new memory or an edit is being saved. A second save is refused
    /// until it finishes, so a double tap (or reopening the form mid-save) can't
    /// create the same memory twice.
    private(set) var isSaving = false
    private var queuedCacheWrite: MemoryRecord?
    var notice: MemoriesNotice?
    /// Set by a comment push (`PaeoniaDeepLink.memory` with `showsComments`) to the memory whose
    /// comments should open. The memory's detail screen clears it once it shows them.
    var commentsRequestedMemoryID: UUID?
    /// Set by Siri's "open this photo" (`PaeoniaDeepLink.memoryPhoto`) to the photo the open
    /// memory should show. The memory's detail screen clears it once it shows the photo.
    var requestedPhotoID: UUID?
    /// Set when a save from the Us tab's visit photo card opens the memory. Its screen celebrates
    /// once and clears it (`MemoryCelebration`).
    var celebrationRequestedMemoryID: UUID?
    /// Set when Siri brought photos for a new memory. The Memories screen opens the form and clears it.
    var isNewMemoryRequested = false

    /// The in-progress new-memory form. It lives here, not in the sheet or the screen,
    /// so a swipe-down or the tab being torn down keeps the work. Changes are saved per
    /// user on the device and restored when the user's session loads. A successful save
    /// or a deliberate discard clears it.
    var draft = MemoryDraft()
    /// A photo taken with the camera button and what the person writes about it, while its form is open.
    var cameraDraft = MemoryDraft()
    var cameraDraftNeedsSaving = false
    var cameraCopy = CameraCopy.unread
    /// Picks that still load, by the draft they were made for.
    var loadingMedia: [UUID: Int] = [:]
    /// `MemoryDraftStoring.changeCount` when this model last read or changed the saved draft.
    @ObservationIgnored var savedDraftChange = 0
    /// The right to save the drafts above. A breakup or a sign-out ends it (`forgetEndedDrafts`).
    @ObservationIgnored var draftToken: LocalPrivacyWriteGuard.Token?
    @ObservationIgnored var pendingImportedPhotos: [UUID: [MemoryDraftMedia]] = [:]
    @ObservationIgnored var pendingDraftSave: Task<Void, Never>?
    /// The last photo from a call that is saving. The next one waits for it.
    @ObservationIgnored var callPhotoSave: Task<UUID?, Never>?

    init(
        memoryService: (any MemoryDataServicing)? = nil,
        operationProvider: (any SyncClientOperationProviding)? = nil,
        attachesMedia: Bool = true,
        mediaImageCache: (any MemoryMediaImageCacheWriting)? = MemoryMediaImageDiskCache(),
        imageProvider: (any MemoryMediaImageProviding)? = MemoryMediaImageService.shared,
        photoSaver: any PhotoLibrarySaving = PhotoLibrarySaver(),
        draftStore: (any MemoryDraftStoring)? = nil
    ) {
        let operationProvider = operationProvider ?? SyncClientOperationFactory.shared
        self.memoryService = memoryService ?? MemoryDataServiceFactory.makeDefault()
        self.operationProvider = operationProvider
        self.mediaPreparation = MemoryMediaPreparation(
            imageCache: mediaImageCache, operationProvider: operationProvider
        )
        self.mediaImageCache = mediaImageCache
        self.attachesMedia = attachesMedia
        self.imageProvider = imageProvider
        self.photoSaver = photoSaver
        self.draftStore = draftStore ?? LocalMemoryDraftStore.shared
    }

    /// Whether photo and video attachment is possible. Scenarios that leave it out pass
    /// `attachesMedia: false`, so those surfaces hide the controls.
    var canAttachPhotos: Bool {
        attachesMedia && coupleID != nil
    }

    /// Wires the tab to the app's sync engine so a just-saved memory is pushed promptly
    /// and the server's canonical copy is pulled back (mirrors the daily-challenge and
    /// location patterns).
    func setLocalChangeSyncHandler(_ handler: (@MainActor @Sendable () async -> Void)?) {
        localChangeSyncHandler = handler
    }

    // MARK: - Configuration

    /// An earlier build can have saved memories for more than one couple of the same user.
    func configure(currentUserID: UUID?, coupleID: UUID?) async {
        let changedUser = self.currentUserID != currentUserID
        guard changedUser || self.coupleID != coupleID else { return }
        // Text typed for the previous user is saved to that user before switching.
        if changedUser { flushDraft() }
        self.currentUserID = currentUserID
        if currentUserID == nil { pendingImportedPhotos.removeAll() }
        resetTimeline(for: coupleID)
        if changedUser { restoreDraft() } else { forgetEndedDrafts() }

        guard currentUserID != nil else { return }

        await load()
        // Initial launch sync already flushes queued writes once deferred startup runs; real user
        // edits call `syncInBackground()` directly so configuring this tab never bypasses launch deferral.
    }

    /// Take the previous couple off screen before reading the new one's memories.
    func updateContext(coupleID: UUID?) {
        guard self.coupleID != coupleID else { return }
        resetTimeline(for: coupleID)
        forgetEndedDrafts()
        Task { await load() }
    }

    private func resetTimeline(for coupleID: UUID?) {
        moment.finish()
        self.coupleID = coupleID
        loadGeneration &+= 1
        shownGeneration = loadGeneration
        queuedCacheWrite = nil
        timeline = []
        joinedMemoryIDs = [:]
        notSentMemoryIDs = []
        hasLoadedOnce = false
        loadFailure = nil
        mediaPreparation.reset()
    }

    // MARK: - Loading

    /// Returns once the timeline shows what was stored when it was called, also when another load has started since.
    func load() async {
        guard let currentUserID, let coupleID else {
            timeline = []
            hasLoadedOnce = true
            return
        }

        loadGeneration &+= 1
        let generation = loadGeneration
        do {
            let records = try await memoryService.loadCachedMemories(
                ownerUserID: currentUserID,
                includeHidden: false
            ).filter { $0.snapshot.coupleID == coupleID }
            let joins = await joinedMemories(
                leaving: timeline.flatMap(\.memories), for: records, ownerUserID: currentUserID
            )
            let notSent = try? await memoryService.memoriesNotSent(ownerUserID: currentUserID)
            guard generation > shownGeneration, currentUserID == self.currentUserID else { return }
            shownGeneration = generation
            joinedMemoryIDs.merge(joins) { $1 }
            timeline = MemoryTimeline.grouped(records)
            notSentMemoryIDs = notSent ?? notSentMemoryIDs
            hasLoadedOnce = true
            loadFailure = nil
        } catch {
            guard generation == loadGeneration, currentUserID == self.currentUserID else { return }
            loadFailure = PaeoniaFailure(error)
            if hasLoadedOnce { notice = .loadFailed }
            logFailure("Reading saved memories failed", error)
        }
    }

    /// Pull-to-refresh: send any queued local memory writes, then re-read the local
    /// cache. Partner changes arrive on their own through the live feed.
    func refresh() async {
        await localChangeSyncHandler?()
        await load()
    }

    /// The current record for a memory id, re-derived from the loaded timeline so a
    /// detail screen keeps showing the latest state after edits and disappears when the
    /// memory is deleted.
    func record(for memoryID: UUID) -> MemoryRecord? {
        for day in timeline {
            if let match = day.memories.first(where: { $0.snapshot.memoryID == memoryID }) {
                return match
            }
        }
        return joinedMemoryIDs[memoryID].flatMap(record(for:))
    }

    // MARK: - Changes

    /// Saves a new memory on this phone and queues it. Title is required, plus at least a note
    /// or one photo or video (the UI enforces both before enabling Save; the guards here are a
    /// backstop). The queued create uploads the photos and videos before the memory, so a save
    /// works without a connection. If a photo cannot be read, nothing is saved and the form
    /// stays put. Content is never silently dropped. Returns whether the memory was saved. A breakup,
    /// a sign-out or another couple meanwhile ends the save without a word, and the form is gone then.
    /// The form gives the haptic for a save that went through, with its moment or without one.
    func createMemory(
        memoryID: UUID = UUID(),
        title: String,
        date: String,
        note: String,
        media: [MemoryDraftMedia],
        place: MemoryPlace? = nil,
        visitID: UUID? = nil,
        from slot: MemoryDraftSlot = .form
    ) async -> Bool {
        // A tap on Save just after a breakup or a sign-out, while the form is still up, is too late.
        guard !isSaving, !forgetEndedDrafts() else { return false }
        guard let permission = savePermission() else {
            notice = .createFailed
            return false
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedNote.isEmpty || !media.isEmpty else { return false }

        isSaving = true
        defer { isSaving = false }
        // An earlier failed save's notice is about that try.
        notice = nil

        guard let prepared = await prepare(
            media, coupleID: permission.coupleID, startingSortOrder: 0, permission: permission
        ) else { return false }
        let created = await perform("Saving a new memory failed", notice: .createFailed) {
            _ = try await self.memoryService.createMemory(
                ownerUserID: permission.userID,
                coupleID: permission.coupleID,
                memoryID: memoryID,
                title: trimmedTitle,
                memoryDate: date,
                noteBody: trimmedNote.isEmpty ? nil : trimmedNote,
                optimisticMedia: prepared.snapshots,
                uploads: prepared.uploads,
                place: place,
                visitID: visitID,
                callID: nil,
                operation: self.operationProvider.makeOperation(),
                privacyToken: permission.token
            )
        }
        guard created else { return false }

        // The queued create now owns the videos' files, and deletes them once they are sent.
        emptyDraft(in: slot)
        mediaPreparation.reset()
        await load()
        syncInBackground()
        return true
    }

    /// Saves the edit form for an existing memory. A title or date the person didn't
    /// touch keeps whatever is current now, so a change the partner made while the
    /// form was open isn't undone. Steps that already went through are skipped when the
    /// person retries after a failure. A partial result carries the saved baseline
    /// so the form can retain only the remaining changes.
    func saveEdits(_ edit: MemoryEdit) async -> MemorySaveResult {
        let title = edit.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSaving, let permission = savePermission(), !title.isEmpty else { return .failed }
        isSaving = true
        defer { isSaving = false }
        notice = nil

        var changed = false
        defer {
            if changed {
                PaeoniaHaptics.memorySaved()
                syncInBackground()
            }
        }
        do {
            if let queued = queuedCacheWrite {
                try await memoryService.repairQueuedCacheWrite(queued)
                queuedCacheWrite = nil
                changed = true
            }
            // A failed read is not evidence that the partner removed the memory.
            let steps = [saveDetails, savePlace, saveNote, removePhotos, { edit, latest, _ in
                await self.addMedia(edit, latest, permission)
            }]
            for step in steps {
                guard let current = try await storedVisibleRecord(edit.base.snapshot.memoryID) else {
                    await noticeRemovalUnlessJoined(edit.base.snapshot.memoryID)
                    return await failedEditResult(edit, changed: changed)
                }
                let result = await step(edit, current, permission.userID)
                changed = changed || result.savedChanges
                if result.hasFailed {
                    return await failedEditResult(edit, changed: changed)
                }
            }
            // Saving a memory the server refused also sends it again.
            changed = await resendRefused(edit.base.snapshot.memoryID, permission) || changed
            await load()
            return .saved
        } catch {
            report("Reading a memory for editing failed", error, notice: .editFailed)
            return await failedEditResult(edit, changed: changed)
        }
    }

    private func failedEditResult(_ edit: MemoryEdit, changed: Bool) async -> MemorySaveResult {
        await load()
        let queued = queuedCacheWrite.flatMap {
            $0.snapshot.memoryID == edit.base.snapshot.memoryID ? $0 : nil
        }
        guard changed || queued != nil else { return .failed }
        let savedRecord = try? await storedVisibleRecord(edit.base.snapshot.memoryID)
        return .partial(savedRecord: queued ?? savedRecord)
    }

    func dismissNotice() {
        notice = nil
    }
}

extension MemoriesViewModel {
    /// Re-reads the timeline whenever the local memory store changes, so a partner's new
    /// memory, edit, note, photo, or delete shows up without a refresh. Runs until the
    /// calling task is cancelled. Call it from a task tied to the screen.
    func observeStoreChanges() async {
        let changes = LocalStoreChanges.changes(in: .memories, .pendingOperations)
        // `configure` does the first load. If it already finished, a write may have landed
        // before this subscription started, so read again.
        if hasLoadedOnce {
            await load()
        }
        for await change in changes where change.ownerUserID == currentUserID {
            if change.domain == .memories {
                await load()
            } else {
                await readNotSentMemories()
            }
        }
    }

    /// Every queued write of the app comes past here, so this leaves the timeline alone.
    private func readNotSentMemories() async {
        guard let currentUserID, coupleID != nil else { return }
        let generation = loadGeneration
        guard let notSent = try? await memoryService.memoriesNotSent(ownerUserID: currentUserID),
              generation == loadGeneration, notSent != notSentMemoryIDs else { return }
        notSentMemoryIDs = notSent
    }
}

extension MemoriesViewModel {
    /// Adds a memory photo or video to the person's photo library, asking for add-only access
    /// the first time.
    func saveToLibrary(_ media: MemoryMediaSnapshot) async {
        let failed: MemoriesNotice = media.isVideo ? .videoSaveFailed : .photoSaveFailed
        let result: PhotoLibrarySaveResult
        var savedStill = false
        if media.isVideo {
            guard let file = try? await VideoFileCache.shared?.fileURL(
                for: media.mediaAssetID, context: media.mediaContext
            ) else {
                notice = failed
                return
            }
            result = await photoSaver.saveVideo(fileURL: file)
        } else {
            guard let data = await imageProvider?.imageData(for: media.mediaAssetID, context: media.mediaContext) else {
                notice = failed
                return
            }
            if let motionAssetID = media.motionAssetID {
                (result, savedStill) = await photoSaver.saveLivePhoto(data) {
                    try await VideoFileCache.shared?.fileURL(
                        for: motionAssetID, context: media.mediaContext, priority: .playback
                    )
                }
            } else {
                result = await photoSaver.saveImage(data)
            }
        }
        switch result {
        case .saved:
            notice = savedStill ? .photoSavedStill : .photoSaved
        case .permissionDenied:
            notice = .photoSaveDenied
        case .failed:
            notice = failed
        }
    }
}

extension MemoriesViewModel {
    // MARK: - Helpers

    /// Runs one local write. On failure it logs, shows `notice`, and returns false. A write to
    /// `memoryID` that finds it gone says the memory was deleted only when it did not join the
    /// partner's memory for a visit.
    func perform(
        _ context: String,
        notice failureNotice: MemoriesNotice,
        memoryID: UUID? = nil,
        joinedNotice: ((MemoryJoinKind) -> MemoriesNotice)? = nil,
        _ write: () async throws -> Void
    ) async -> Bool {
        do {
            try await write()
            return true
        } catch {
            if let memoryID, error as? MemoryDataServiceError == .missingMemory {
                await noticeRemovalUnlessJoined(memoryID, joinedNotice: joinedNotice)
            } else {
                report(context, error, notice: failureNotice)
            }
            return false
        }
    }

    /// Shows the right notice for a failed local write and logs it.
    func report(_ context: String, _ error: Error, notice failureNotice: MemoriesNotice) {
        // The couple ended or the person signed out, so there is nothing to try again.
        if error is LocalPrivacyWriteGuard.WriteError { return }
        if let queued = error as? QueuedMemoryCacheWriteFailure {
            queuedCacheWrite = queued.record
        }
        switch error as? MemoryDataServiceError {
        case .missingMemory:
            notice = .memoryRemoved
        case .titleTooLong, .noteTooLong:
            notice = .textTooLong
        default:
            logFailure(context, error)
            notice = failureNotice
        }
    }

    /// The stored record, if the memory still exists and isn't waiting to be deleted.
    func storedVisibleRecord(_ memoryID: UUID) async throws -> MemoryRecord? {
        guard let currentUserID,
              let record = try await memoryService.loadCachedMemory(ownerUserID: currentUserID, memoryID: memoryID),
              currentUserID == self.currentUserID, record.snapshot.coupleID == coupleID,
              record.snapshot.isVisible,
              record.syncStatus != .pendingDelete
        else { return nil }
        return record
    }

    /// Queued writes are already durable locally, so the UI never waits on sync. Flush
    /// in the background, then reload so the server's canonical copy replaces the
    /// optimistic one once it lands.
    func syncInBackground() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await localChangeSyncHandler?()
            await load()
        }
    }

    func logFailure(_ context: String, _ error: Error) {
        #if DEBUG
        logger.error("\(context, privacy: .public): \(error.logDescription)")
        #endif
    }
}
