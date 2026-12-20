import CoreGraphics
import Foundation
import PencilKit
#if DEBUG
import OSLog
#endif

/// Identity needed to label a synced drawing with the right nickname.
nonisolated struct WidgetSyncIdentity: Hashable, Sendable {
    let currentUserID: UUID?
    let currentDisplayName: String?
    let partnerDisplayName: String?
}

/// Downloads a payload object. Abstracted so the sync pipeline is testable
/// without the network.
nonisolated protocol WidgetPayloadDownloading: Sendable {
    func download(from url: URL) async throws -> Data
}

nonisolated struct URLSessionWidgetPayloadDownloader: WidgetPayloadDownloading {
    func download(from url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.timeoutInterval = 30
        return try await PaeoniaConvexClient.withDeadline(.seconds(45)) { [request] in
            let (file, response) = try await URLSession.paeonia.download(for: request)
            defer { try? FileManager.default.removeItem(at: file) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return try EncryptedMediaDownload.ciphertext(at: file, limit: MediaFileIdentity.widgetPayloadLimit)
        }
    }
}

/// Pulls the couple's latest active revision and shows it locally (widget +
/// in-app canvas). This is what makes a partner's drawing actually appear.
nonisolated protocol WidgetCanvasSyncing: Sendable {
    func sync(identity: WidgetSyncIdentity) async
    func hideForPrivacy() async
    func clearForPrivacy() async
}

nonisolated protocol WidgetCanvasSyncStore: WidgetCanvasManaging {
    /// Only a definitely missing file returns nil. A locked file must keep its upload marker.
    func readDrawingForRetry() async throws -> Data?
}

actor WidgetCanvasSyncService: WidgetCanvasSyncing {
    private let descriptions: (any WidgetDrawingDescriptionCaching)?
    private let gateway: any WidgetCanvasGateway
    private let localStore: any WidgetCanvasSyncStore
    private let downloader: any WidgetPayloadDownloading
    private let pendingStore: WidgetPendingUploadStore
    private let pendingUploader: (any WidgetCanvasUploading)?
    private var pendingRetryTask: Task<Void, Never>?
    private let defaults: UserDefaults
    private nonisolated static let lastSyncedKey = "paeonia.widgetCanvas.lastSyncedRevisionID"
    /// A revision whose drawing did not decode. It is not downloaded again.
    private nonisolated static let undecodableKey = "paeonia.widgetCanvas.undecodableRevisionID"
    private var inFlightSync: (identity: WidgetSyncIdentity, task: Task<Void, Never>)?
    private var pendingRerunIdentities: Set<WidgetSyncIdentity> = []
    private var privacyGeneration: UInt64 = 0
    private var privacyResetCount = 0

    #if DEBUG
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "no.paeonia.app",
        category: "WidgetSync"
    )
    #endif

    init(
        gateway: any WidgetCanvasGateway,
        localStore: any WidgetCanvasSyncStore,
        downloader: any WidgetPayloadDownloading = URLSessionWidgetPayloadDownloader(),
        pendingStore: WidgetPendingUploadStore = .shared,
        pendingUploader: (any WidgetCanvasUploading)? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.descriptions = localStore as? any WidgetDrawingDescriptionCaching
        self.gateway = gateway
        self.localStore = localStore
        self.downloader = downloader
        self.pendingStore = pendingStore
        self.pendingUploader = pendingUploader
        self.defaults = defaults
    }

    func sync(identity: WidgetSyncIdentity) async {
        await sync(identity: identity, privacyGeneration: privacyGeneration)
    }

    private func sync(identity: WidgetSyncIdentity, privacyGeneration expectedGeneration: UInt64) async {
        guard privacyResetCount == 0,
              expectedGeneration == privacyGeneration,
              !Task.isCancelled
        else {
            return
        }

        if let inFlightSync {
            if inFlightSync.identity == identity {
                // The active pass may already have read the server state. Queue
                // a trailing pass and await the *whole loop*, not only the first
                // request, so a refresh control cannot settle while its re-check
                // is still running.
                pendingRerunIdentities.insert(identity)
                await inFlightSync.task.value
                return
            }

            // Identity changes are rare (sign-out/re-pair) and must not run two
            // downloads against one local canvas concurrently. Let the prior
            // owner settle, then re-enter against the latest in-flight state.
            await inFlightSync.task.value
            await sync(identity: identity, privacyGeneration: expectedGeneration)
            return
        }

        let syncTask = Task {
            await self.runSyncLoop(identity: identity, privacyGeneration: expectedGeneration)
        }
        inFlightSync = (identity, syncTask)
        await syncTask.value
    }

    /// Runs until no caller requested another observation pass while the prior
    /// pass was suspended in network or disk work. All matching callers await
    /// this task, so completion means the coalesced refresh is genuinely done.
    private func runSyncLoop(identity: WidgetSyncIdentity, privacyGeneration expectedGeneration: UInt64) async {
        var knowsDrawing = false
        repeat {
            pendingRerunIdentities.remove(identity)
            knowsDrawing = await performSync(identity: identity)
        } while !Task.isCancelled
            && privacyResetCount == 0
            && expectedGeneration == privacyGeneration
            && pendingRerunIdentities.contains(identity)

        // Clear inside the loop task before it completes. Otherwise a new
        // caller can observe a completed task still registered as in-flight,
        // queue a rerun that nothing is left to execute, and falsely settle.
        if inFlightSync?.identity == identity {
            inFlightSync = nil
        }

        if knowsDrawing, !Task.isCancelled, privacyResetCount == 0, expectedGeneration == privacyGeneration,
           Self.isAwaitingSync(defaults: defaults) {
            await Self.finishAwaitingSync(defaults: defaults)
        }
    }

    func clearForPrivacy() async {
        privacyGeneration &+= 1
        privacyResetCount += 1
        await stopInFlightSyncForPrivacy()
        pendingStore.clearAll()
        Self.clearPersistedState(defaults: defaults)
        await localStore.clearForPrivacy()
        privacyResetCount -= 1
    }

    func hideForPrivacy() async {
        privacyGeneration &+= 1
        privacyResetCount += 1
        await stopInFlightSyncForPrivacy()
        Self.clearPersistedState(defaults: defaults)
        await localStore.hideForPrivacy()
        privacyResetCount -= 1
    }

    private func stopInFlightSyncForPrivacy() async {
        cancelPendingRetry()
        let runningTask = inFlightSync?.task
        runningTask?.cancel()
        pendingRerunIdentities.removeAll()
        if let runningTask {
            await runningTask.value
        }
        inFlightSync = nil
    }

    /// The revision this device last showed or confirmed as its own. The live
    /// feed compares it with the pushed canvas to decide whether a sync is due.
    nonisolated static func lastSyncedRevisionID(defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: lastSyncedKey)
    }

    nonisolated static func clearPersistedState(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: lastSyncedKey)
        defaults.removeObject(forKey: undecodableKey)
        defaults.set(true, forKey: awaitingSyncKey)
    }

    /// Returns whether this phone now knows the couple's drawing: the server said there is none,
    /// or this phone shows the one it named. A sync that failed, such as one a push starts while
    /// the person has no couple, knows nothing.
    private func performSync(identity: WidgetSyncIdentity) async -> Bool {
        guard !Task.isCancelled else { return false }
        #if DEBUG
        logger.debug("Widget canvas sync started.")
        #endif

        guard await readyToPull(identity: identity) else { return false }

        do {
            guard let state = try await gateway.getCanvasState() else { return true }
            try Task.checkCancellation()
            if state.unreadable == true {
                guard !pendingStore.hasPending else { return false }
                Self.clearPersistedState(defaults: defaults)
                await localStore.removeUnreadableDrawing(unlessPendingIn: pendingStore)
                return !pendingStore.hasPending
            }
            guard let revisionID = state.activeRevisionID,
                  let mediaAssetID = state.payloadMediaAssetID
            else {
                return true
            }

            try await updateDescription(of: state, revisionID: revisionID, identity: identity)
            if await skipsDownload(of: state, revisionID: revisionID, identity: identity) {
                return true
            }

            try await applyRemoteRevision(
                state,
                revisionID: revisionID,
                mediaAssetID: mediaAssetID,
                identity: identity
            )
            try await updateDescription(of: state, revisionID: revisionID, identity: identity)
            return await localStore.isShowingSavedDrawing()
        } catch {
            #if DEBUG
            logger.error("Widget sync failed: \(error.logDescription)")
            #endif
            return false
        }
    }

    /// A locked marker still protects an unconfirmed local drawing.
    private func canPullRemoteDrawing() async -> Bool {
        guard let snapshot = pendingStore.pendingSnapshot else { return !pendingStore.hasPending }
        return await retryPendingUploadIfNeeded(snapshot)
    }

    private func updateDescription(of state: WidgetCanvasState, revisionID: UUID,
                                   identity: WidgetSyncIdentity) async throws {
        guard !Task.isCancelled, let owner = identity.currentUserID,
              let version = state.descriptionVersion else { return }
        try await descriptions?.updateDescription(.remote(text: state.bounds?.accessibilityText, version: version),
                                               revisionID: revisionID,
                                               privacyToken: LocalPrivacyWriteGuard.shared.token(ownerUserID: owner))
    }

    /// True when this device already shows `revisionID`. A privacy hide (a lapsed
    /// subscription) removes the drawing from the widget but keeps it on this
    /// device, so nothing counts as shown until the widget has a drawing again.
    private func skipsDownload(
        of state: WidgetCanvasState,
        revisionID: UUID,
        identity: WidgetSyncIdentity
    ) async -> Bool {
        guard await localStore.isShowingSavedDrawing() else {
            return false
        }
        if revisionID.uuidString == defaults.string(forKey: Self.lastSyncedKey) {
            return !(await needsRelabel(of: state, identity: identity))
        }
        // Our own latest revision is already on this device; just mark it seen
        // so we never pull it back over newer local work.
        if let currentUserID = identity.currentUserID,
           state.activeRevisionAuthorUserID == currentUserID {
            defaults.set(revisionID.uuidString, forKey: Self.lastSyncedKey)
            return true
        }
        return false
    }

    /// True when the partner's drawing on this device carries another name than the one this
    /// person now sees for the partner, for example after setting a nickname. The drawing is
    /// published again with the new name. A drawing saved without a name stays as it is.
    private func needsRelabel(of state: WidgetCanvasState, identity: WidgetSyncIdentity) async -> Bool {
        guard let authorID = state.activeRevisionAuthorUserID,
              authorID != identity.currentUserID,
              let shownName = await localStore.loadSavedSnapshot()?.authorName,
              let currentName = Self.authorName(for: authorID, identity: identity)
        else {
            return false
        }
        return shownName != currentName
    }

    private func retryPendingUploadIfNeeded(_ snapshot: WidgetPendingUploadSnapshot) async -> Bool {
        guard pendingStore.shouldRetry(snapshot) else {
            return false
        }

        do {
            let data = try await localStore.readDrawingForRetry()
            // A privacy reset, another save or an upload may have passed us during the read.
            guard !Task.isCancelled, pendingStore.pendingSnapshot == snapshot else { return false }
            guard let drawingData = data else {
                pendingStore.clearPending(snapshot.publicationID)
                return !pendingStore.hasPending
            }
            guard WidgetCanvasUploadService.sha256Hex(of: drawingData) == snapshot.contentHash,
                  (try? PKDrawing(data: drawingData)) != nil, let pendingUploader else { return false }
            try await pendingUploader.uploadPending(snapshot.uploadPayload(with: drawingData))
            return !Task.isCancelled && !pendingStore.hasPending
        } catch {
            #if DEBUG
            logger.error("Pending widget upload retry failed: \(error.logDescription)")
            #endif
            return false
        }
    }

    nonisolated static func authorName(for authorID: UUID?, identity: WidgetSyncIdentity) -> String? {
        guard let authorID else {
            return nil
        }
        if let currentUserID = identity.currentUserID, authorID == currentUserID {
            return identity.currentDisplayName
        }
        return identity.partnerDisplayName
    }
}

nonisolated struct NoOpWidgetCanvasSync: WidgetCanvasSyncing {
    func sync(identity: WidgetSyncIdentity) {}
    func hideForPrivacy() {}
    func clearForPrivacy() {}
}

nonisolated enum WidgetCanvasSyncServiceFactory {
    static let shared: any WidgetCanvasSyncing = makeLive()

    static func makeDefault() -> any WidgetCanvasSyncing {
        shared
    }

    private static func makeLive() -> any WidgetCanvasSyncing {
        guard let client = try? PaeoniaConvexClientProvider.shared.client() else {
            return NoOpWidgetCanvasSync()
        }
        // The drawing screen's uploader, so a retry here queues behind a send
        // that is already running instead of uploading the same drawing twice.
        return WidgetCanvasSyncService(
            gateway: LiveWidgetCanvasGateway(client: client),
            localStore: WidgetCanvasService.shared,
            pendingStore: WidgetPendingUploadStore.shared,
            pendingUploader: WidgetCanvasUploadServiceFactory.shared
        )
    }
}

extension WidgetCanvasSyncService {
    fileprivate nonisolated static let awaitingSyncKey = "paeonia.widgetCanvas.awaitingSync"

    /// The local canvas was cleared and no sync has learned the couple's drawing since, so having
    /// no drawing on this phone says nothing yet about it. Home's tile waits for the sync.
    nonisolated static func isAwaitingSync(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: awaitingSyncKey)
    }

    /// A sync learned the couple's drawing, or that there is none, so the tile can show what is here.
    nonisolated static func finishAwaitingSync(defaults: UserDefaults = .standard) async {
        defaults.removeObject(forKey: awaitingSyncKey)
        await MainActor.run {
            NotificationCenter.default.post(name: .paeoniaWidgetCanvasDidUpdate, object: nil)
        }
    }
}

// Applying the partner's revision.
extension WidgetCanvasSyncService {
    /// Downloads the partner's revision, persists it (which re-renders previews
    /// and reloads the widget), marks it seen, and tells an open drawing screen
    /// to refresh.
    private func applyRemoteRevision(
        _ state: WidgetCanvasState,
        revisionID: UUID,
        mediaAssetID: UUID,
        identity: WidgetSyncIdentity
    ) async throws {
        let reference = WidgetDrawingReference(
            revisionID: revisionID, mediaAssetID: mediaAssetID, authorUserID: state.activeRevisionAuthorUserID
        )
        guard revisionID.uuidString != defaults.string(forKey: Self.undecodableKey),
              let data = try await gateway.downloadPayload(reference, using: downloader)
        else {
            return
        }

        try Task.checkCancellation()
        // Required precondition: only show data we can re-render.
        guard (try? PKDrawing(data: data)) != nil else {
            defaults.set(revisionID.uuidString, forKey: Self.undecodableKey)
            return
        }

        let canvasSide = state.bounds?.canvasSide ?? Double(WidgetDrawingViewModel.fallbackCanvasSide)
        let authorName = Self.authorName(for: state.activeRevisionAuthorUserID, identity: identity)

        // The download took a while. If the person saved a drawing meanwhile, it
        // is marked as not sent yet and is newer than this one, so keep it.
        guard !pendingStore.hasPending else {
            return
        }

        // Persists locally, reloads the widget, and posts
        // `.paeoniaWidgetCanvasDidUpdate` so open in-app surfaces refresh.
        try await localStore.saveDescribedDrawing(
            data,
            canvasSize: CGSize(width: canvasSide, height: canvasSide),
            authorName: authorName,
            createdAt: state.revisionCreatedAt ?? Date(),
            revisionID: revisionID,
            accessibilityText: state.bounds?.accessibilityText,
            publicationID: nil
        )

        try Task.checkCancellation()
        defaults.set(revisionID.uuidString, forKey: Self.lastSyncedKey)
    }
}

private extension WidgetCanvasSyncService {
    func readyToPull(identity: WidgetSyncIdentity) async -> Bool {
        guard await canPullRemoteDrawing() else {
            schedulePendingRetry(identity: identity)
            return false
        }
        cancelPendingRetry()
        return !Task.isCancelled && privacyResetCount == 0
    }

    func cancelPendingRetry() {
        pendingRetryTask?.cancel()
        pendingRetryTask = nil
    }

    func schedulePendingRetry(identity: WidgetSyncIdentity) {
        guard pendingRetryTask == nil, !Task.isCancelled, privacyResetCount == 0 else { return }
        let generation = privacyGeneration
        pendingRetryTask = Task { [weak self] in
            await Self.waitBeforePendingRetry()
            await self?.retryIfCurrent(identity, generation: generation)
        }
    }

    func retryIfCurrent(_ identity: WidgetSyncIdentity, generation: UInt64) async {
        guard !Task.isCancelled, generation == privacyGeneration else { return }
        pendingRetryTask = nil
        if pendingStore.hasPending {
            await sync(identity: identity, privacyGeneration: generation)
        }
    }

    nonisolated static func waitBeforePendingRetry() async {
        // Retry after a short delay or immediately when the network path changes.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await Task.sleep(for: .seconds(5)) }
            group.addTask {
                for await _ in NetworkReconnectSignal.shared.reconnects() {
                    return
                }
                try? await Task.sleep(for: .seconds(86_400))
            }
            _ = await group.next()
            group.cancelAll()
        }
    }
}
