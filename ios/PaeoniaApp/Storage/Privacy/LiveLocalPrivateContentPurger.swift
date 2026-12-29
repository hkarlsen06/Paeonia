import AppIntents
import Foundation

actor LiveLocalPrivateContentPurger: LocalPrivateContentPurging {
    private let widgetSync: any WidgetCanvasSyncing
    private let widgetCanvas: any WidgetCanvasManaging
    private let partnerAvatar: (any PartnerAvatarSharing)?
    private let dailyAnswerMediaCache: (any DailyAnswerMediaCacheClearing)?
    private let memoryMediaCache: (any MemoryMediaImageCacheClearing)?
    private let videoFileCache: VideoFileCache?
    private let profilePhotoCache: (any ProfilePhotoImageCacheClearing)?
    private let dailyAnswerMediaDraftStore: any DailyAnswerMediaDraftStoring
    private let dailyChallengeSnapshotCache: any DailyChallengeSnapshotCaching
    private let threadChatCache: any ThreadChatCaching
    private let gamesCache: any GamesCaching
    private let storyChainCache: any StoryChainCaching
    private let exquisiteCorpseCache: any ExquisiteCorpseCaching
    private let boardGamesCache: any BoardGamesCaching
    private let gameDrawingStore: any GameDrawingStoring
    private let mindMeldCache: any MindMeldCaching
    private let consensioCache: any ConsensioCaching
    private let guessMySpotCache: any GuessMySpotCaching
    private let guessMySpotPhotos: any GuessMySpotPhotoStoring
    private let piccanteCache: PiccanteCache
    private let lookBackCache: any LookBackCaching
    private let heartsCache: any HeartsCaching
    private let coupleDatesCache: any CoupleDatesCaching
    private let visitsCache: any VisitsCaching
    private let favoritesCache: any FavoritesCaching
    private let storiesCache: any StoriesCaching
    private let mailCache: any MailCaching
    private let recapCache: any RecapCaching
    private let reactionsCache: any ReactionsCaching
    private let topicsCache: any TopicsCaching
    private let historyArchive: HistoryArchive
    private let profilePhotoDiskCache: any ProfilePhotoImageCaching
    private let temporaryDirectory: URL
    private let partnerNameNotifications: PartnerNameNotifications
    private let encryption: PaeoniaEncryption
    private let offlineApprovals: OfflineApprovalStore
    private let mediaUploads: any OutgoingFilesClearing
    private let waitingLetters: any WaitingLetterStoring
    private let forgetPartnerContact: @Sendable () async -> Void
    private let webCache: URLCache
    private let shareMenu: ShareMenuStore

    init(
        widgetSync: any WidgetCanvasSyncing = WidgetCanvasSyncServiceFactory.shared,
        widgetCanvas: any WidgetCanvasManaging = WidgetCanvasService.shared,
        partnerAvatar: (any PartnerAvatarSharing)? = PartnerAvatarSharingServiceFactory.shared,
        dailyAnswerMediaCache: (any DailyAnswerMediaCacheClearing)? = DailyAnswerMediaImageService.shared,
        memoryMediaCache: (any MemoryMediaImageCacheClearing)? = MemoryMediaImageService.shared,
        videoFileCache: VideoFileCache? = VideoFileCache.shared,
        profilePhotoCache: (any ProfilePhotoImageCacheClearing)? = ProfilePhotoImageService.shared,
        dailyAnswerMediaDraftStore: any DailyAnswerMediaDraftStoring = FileDailyAnswerMediaDraftStore.live(),
        dailyChallengeSnapshotCache: any DailyChallengeSnapshotCaching = FileDailyChallengeSnapshotCache.live(),
        threadChatCache: any ThreadChatCaching = FileThreadChatCache.shared,
        gamesCache: any GamesCaching = FileGamesCache.shared,
        storyChainCache: any StoryChainCaching = FileStoryChainCache.shared,
        exquisiteCorpseCache: any ExquisiteCorpseCaching = FileExquisiteCorpseCache.shared,
        boardGamesCache: any BoardGamesCaching = FileBoardGamesCache.shared,
        gameDrawingStore: any GameDrawingStoring = FileGameDrawingStore.shared,
        mindMeldCache: any MindMeldCaching = FileMindMeldCache.shared,
        consensioCache: any ConsensioCaching = FileConsensioCache.shared,
        guessMySpotCache: any GuessMySpotCaching = FileGuessMySpotCache.shared,
        guessMySpotPhotos: any GuessMySpotPhotoStoring = FileGuessMySpotPhotoStore.shared,
        piccanteCache: PiccanteCache = .shared,
        lookBackCache: any LookBackCaching = FileLookBackCache.shared,
        heartsCache: any HeartsCaching = FileHeartsCache.shared,
        coupleDatesCache: any CoupleDatesCaching = FileCoupleDatesCache.shared,
        visitsCache: any VisitsCaching = FileVisitsCache.shared,
        favoritesCache: any FavoritesCaching = FileFavoritesCache.shared,
        storiesCache: any StoriesCaching = FileStoriesCache.shared,
        mailCache: any MailCaching = FileMailCache.shared,
        recapCache: any RecapCaching = FileRecapCache.shared,
        reactionsCache: any ReactionsCaching = FileReactionsCache.shared,
        topicsCache: any TopicsCaching = FileTopicsCache.shared,
        historyArchive: HistoryArchive = .shared,
        profilePhotoDiskCache: any ProfilePhotoImageCaching = FileProfilePhotoImageCache.live(),
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        partnerNameNotifications: PartnerNameNotifications = .shared,
        encryption: PaeoniaEncryption = .shared,
        offlineApprovals: OfflineApprovalStore = .shared,
        mediaUploads: any OutgoingFilesClearing = OutgoingFiles.shared,
        waitingLetters: any WaitingLetterStoring = WaitingLetterStore.shared,
        forgetPartnerContact: @escaping @Sendable () async -> Void = PartnerContact.forget,
        webCache: URLCache = .shared,
        shareMenu: ShareMenuStore = .live
    ) {
        self.widgetSync = widgetSync
        self.widgetCanvas = widgetCanvas
        self.partnerAvatar = partnerAvatar
        self.dailyAnswerMediaCache = dailyAnswerMediaCache
        self.memoryMediaCache = memoryMediaCache
        self.videoFileCache = videoFileCache
        self.profilePhotoCache = profilePhotoCache
        self.dailyAnswerMediaDraftStore = dailyAnswerMediaDraftStore
        self.dailyChallengeSnapshotCache = dailyChallengeSnapshotCache
        self.threadChatCache = threadChatCache
        self.gamesCache = gamesCache
        self.storyChainCache = storyChainCache
        self.exquisiteCorpseCache = exquisiteCorpseCache
        self.boardGamesCache = boardGamesCache
        self.gameDrawingStore = gameDrawingStore
        self.mindMeldCache = mindMeldCache
        self.consensioCache = consensioCache
        self.guessMySpotCache = guessMySpotCache
        self.guessMySpotPhotos = guessMySpotPhotos
        self.piccanteCache = piccanteCache
        self.lookBackCache = lookBackCache
        self.heartsCache = heartsCache
        self.coupleDatesCache = coupleDatesCache
        self.visitsCache = visitsCache
        self.favoritesCache = favoritesCache
        self.storiesCache = storiesCache
        self.mailCache = mailCache
        self.recapCache = recapCache
        self.reactionsCache = reactionsCache
        self.topicsCache = topicsCache
        self.historyArchive = historyArchive
        self.profilePhotoDiskCache = profilePhotoDiskCache
        self.temporaryDirectory = temporaryDirectory
        self.partnerNameNotifications = partnerNameNotifications
        self.encryption = encryption
        self.offlineApprovals = offlineApprovals
        self.mediaUploads = mediaUploads
        self.waitingLetters = waitingLetters
        self.forgetPartnerContact = forgetPartnerContact
        self.webCache = webCache
        self.shareMenu = shareMenu
    }
}

extension LiveLocalPrivateContentPurger {
    func purge(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) async {
        // Remove eligibility now. The retryable file purge below also verifies removal.
        try? offlineApprovals.invalidate()
        encryption.lock()
        try? shareMenu.purge(for: scope)
        // iOS goes on sending while the rest is deleted, unless it is told first.
        if scope != .relationshipAccessHidden { await mediaUploads.stop() }
        if scope == .departingUser {
            await UserDefaultsAuthSessionCache.shared.clear(ownerUserID: ownerUserID)
        }
        let savedDrawing = await widgetCanvas.loadSavedDrawing()
        let keepsFirstDayUpload = Self.keepsUnsentFirstDayDrawing(
            scope: scope,
            pending: WidgetPendingUploadStore.shared.pendingSnapshot,
            savedDrawing: savedDrawing
        )
        await purgeWidgetsAndMediaCaches(scope: scope, keepsSavedDrawing: keepsFirstDayUpload)
        await purgeContentCaches(scope: scope, ownerUserID: ownerUserID)

        WidgetSyncIdentityStore.shared.clear()
        CallPartner.clearCache()
        await PartnerContact.withdrawOffer()
        // The partner's card in Contacts holds their name and photo. The person put it there, so it
        // stays while premium has lapsed and works again when premium is back.
        if scope != .relationshipAccessHidden { await forgetPartnerContact() }
        // The call controls show the partner's name, and the purge deleted the snapshot it came from.
        LockScreenWidgetReloader.reloadControls()
        partnerNameNotifications.forget()
        WidgetCanvasSyncService.clearPersistedState()
        // Delivered alerts name the partner and point into this relationship.
        DeliveredNotifications.clearAll()

        let shouldPurgeOwnedContent = scope != .relationshipAccessHidden
        if shouldPurgeOwnedContent {
            FileThreadChatVoiceDraftStore.shared.clearAll()
            FileThreadChatAttachmentDraftStore.shared.clearAll()
            dailyAnswerMediaDraftStore.clearAll()
            await mailCache.clearDrafts()
            Self.removeTemporaryVoiceFiles(in: temporaryDirectory)
            MemoryPhotoInbox.clearAll()
            if !keepsFirstDayUpload {
                WidgetPendingUploadStore.shared.clearAll()
            }
        }

        await Self.clearAppState(for: ownerUserID, scope: scope, purgeOwnedContent: shouldPurgeOwnedContent)
    }

    @MainActor
    private static func clearAppState(for ownerUserID: UUID, scope: LocalPrivacyPurgeScope, purgeOwnedContent: Bool) {
        // Location updates while closed belong to this account and couple.
        if scope == .relationshipAccessHidden {
            LocationUpdateController.shared.suspendUpdatesWhileClosed()
        } else {
            LocationUpdateController.shared.resetUpdatesWhileClosed()
        }
        PresenceAvatarVisibility().clear()
        LatestWidgetDrawing.shared.clear()
        CallQuickActions.clear()
        TalkStatusOutbox.appGroup.clear()
        if !PaeoniaApp.isHostingUnitTests, #available(iOS 27.3, *) {
            PaeoniaChatShortcuts.updateAppShortcutParameters()
        }
        if purgeOwnedContent {
            UserDefaultsDailyChallengeDraftStore.shared.clearDrafts(for: ownerUserID)
            LocalMemoryDraftStore.shared.clearDraft(for: ownerUserID)
            FileWidgetDrawingDraftStore.shared.clearDraft(for: ownerUserID)
            UserDefaultsPairingCelebrationStore.shared.clearAll()
        }
        if scope == .departingUser {
            UserDefaultsPairingInviteStore.shared.clearInvite(for: ownerUserID.uuidString)
            UserDefaultsPairingJoinInviteStore.shared.clearInvite()
            UserDefaults.standard
                .removeObject(forKey: ThreadChatViewOnceDestination.hasSentViewOnceKey)
            PushRegistrationFingerprintStore.resetAll()
            // A sign-in token for the account that is leaving.
            ConvexTokenStore.clear()
            ReactionPalette.shared.clearAll()
            DrawingRecentColors.shared.clearAll()
            MemoryMomentTurns().clear()
            // The next person on this phone starts without the lock.
            AppLockModel.shared.reset()
            // First day text belongs to no couple, so only sign-out clears it.
            UserDefaultsFirstDayAnswerDraftStore.shared.clearAll(for: ownerUserID)
            UserDefaultsFirstDayAnswerDraftStore.shared.forgetSaved(for: ownerUserID)
        }
    }

    /// The inviter's unsent first drawing belongs to no couple. Leaving keeps the
    /// drawing and its "not sent yet" marker. Sign-out clears both.
    nonisolated static func keepsUnsentFirstDayDrawing(
        scope: LocalPrivacyPurgeScope,
        pending: WidgetPendingUploadSnapshot?,
        savedDrawing: Data?
    ) -> Bool {
        guard case .relationshipContentPurged = scope,
              let pending, pending.isFirstDay,
              let savedDrawing
        else {
            return false
        }
        return WidgetCanvasUploadService.sha256Hex(of: savedDrawing) == pending.contentHash
    }

    /// `keepsSavedDrawing` removes only what the widget shows, like a hide.
    private func purgeWidgetsAndMediaCaches(scope: LocalPrivacyPurgeScope, keepsSavedDrawing: Bool) async {
        if scope == .relationshipAccessHidden || keepsSavedDrawing {
            await widgetSync.hideForPrivacy()
            await widgetCanvas.hideForPrivacy()
        } else {
            await widgetSync.clearForPrivacy()
            await widgetCanvas.clearForPrivacy()
        }
        // First, so no video download that started before the purge finishes after the
        // image caches below are empty.
        await videoFileCache?.clearAll()
        await partnerAvatar?.clear()
        await dailyAnswerMediaCache?.clearAll()
        await MainActor.run { DailyVoicePlaybackView.clearLoadedAssetIDs() }
        await memoryMediaCache?.clearAll()
        await profilePhotoCache?.clearAll()
    }

    /// The owner is unchanged. Keep pending messages, uploads, withdrawals, edits and drafts.
    /// HistoryRefresh redacts the three mixed outbox / history caches separately.
    func forgetEarlierArchive(owner: UUID, couple: UUID, lostArchive: Bool = false) async throws {
        if lostArchive {
            await LocationUpdateController.shared.resetUpdatesWhileClosed(owner: owner, couple: couple)
        }
        WidgetSyncIdentityStore.shared.clear()
        await purgeWidgetsAndMediaCaches(scope: .relationshipAccessHidden, keepsSavedDrawing: true)
        try await WidgetCanvasService.shared.resetArchiveProjection(owner: owner, couple: couple)
        await purgeDerivedCaches(scope: .relationshipAccessHidden)
        CallPartner.clearCache()
        LockScreenWidgetReloader.reloadControls()
        await DeliveredNotifications.clearAll(keepingJoinOf: couple)
        await MainActor.run {
            SiriAppContext.shared.dailyChallenge = nil
            LatestWidgetDrawing.shared.clear()
            CallQuickActions.clear()
        }
        // The owner is unchanged, so a stalled removal may finish after the unlock that waits here.
        do {
            try await SiriEntityIndexer.shared.removeAllEntities(within: .seconds(1))
        } catch is SiriEntityRemovalStalled {}
        var failure: (any Error)?
        for group in [LocalPrivateFileGroup.approval, .exports, .caches] {
            do {
                try await removePrivateFiles(group, ownerUserID: owner, scope: .relationshipAccessHidden)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }

    private func purgeContentCaches(scope: LocalPrivacyPurgeScope, ownerUserID: UUID) async {
        if scope == .relationshipAccessHidden {
            await threadChatCache.hideSharedChats(ownerUserID: ownerUserID)
        } else {
            await threadChatCache.clearAll()
        }
        try? await removeStories(scope: scope)
        await reactionsCache.clearAll()
        await purgeDerivedCaches(scope: scope)
    }

    private func removeStories(scope: LocalPrivacyPurgeScope) async throws {
        guard scope == .relationshipAccessHidden else { return await storiesCache.clearAll() }
        try await storiesCache.hideStories()
    }

    private func purgeDerivedCaches(scope: LocalPrivacyPurgeScope) async {
        dailyChallengeSnapshotCache.clearAll()
        await gamesCache.clearAll()
        // What the person wrote and never got sent is their own, and waits out a temporary hide.
        if scope == .relationshipAccessHidden {
            await storyChainCache.hideStories()
            await mindMeldCache.hideSharedGame()
            await consensioCache.hideSharedGame()
            await guessMySpotCache.hideSharedGame()
            await piccanteCache.hideSharedGame()
        } else {
            await storyChainCache.clearAll()
            await mindMeldCache.clearAll()
            await consensioCache.clearAll()
            await guessMySpotCache.clearAll()
            await piccanteCache.clearAll()
        }
        // These are owned unsent photos and drafts, not a shared-media cache.
        // A temporary access hide must allow the same send to resume later.
        if scope != .relationshipAccessHidden { guessMySpotPhotos.clearAll() }
        await heartsCache.clearAll()
        await coupleDatesCache.clearAll()
        await visitsCache.clearAll()
        await favoritesCache.clearAll()
        await mailCache.clearAll()
        await topicsCache.clearAll()
        await historyArchive.clearAll()
        await exquisiteCorpseCache.clearAll()
        await boardGamesCache.clearAll()
        lookBackCache.clearAll()
        recapCache.clearAll()
        BoardMarkRenderer.removeAll()
        MemoryImageDecoding.removeAll()
        gameDrawingStore.purge(for: scope)
    }

    func removePrivateFiles(
        _ group: LocalPrivateFileGroup, ownerUserID: UUID, scope: LocalPrivacyPurgeScope
    ) async throws {
        switch group {
        case .approval:
            // The initial purge already fenced out late approvals. A history
            // refresh also drops the snapshot but preserves the current unlock.
            try offlineApprovals.removeSnapshot()
        case .invitations:
            try await PrivatePairingInvites.forgetAll(for: ownerUserID)
        case .exports:
            try DataExportWorkspace.purge()
        case .sealedOperations:
            try encryption.purge()
        case .mediaUploads:
            try await mediaUploads.removeAll()
        case .recoveryFiles:
            try AppStoragePrivacy.purgeRecoveryFiles()
        case .caches:
            let letter = Result { try waitingLetters.purge(ownerUserID: ownerUserID, scope: scope) }
            try await removeCachedFiles(scope: scope)
            try letter.get()
        case .stories:
            try await removeStories(scope: scope)
        case .shareMenu:
            try shareMenu.purge(for: scope)
        }
    }

    private func removeCachedFiles(scope: LocalPrivacyPurgeScope) async throws {
        // Earlier builds sent backend calls and media downloads through URLSession.shared,
        // which kept the responses here on disk.
        webCache.removeAllCachedResponses()
        let urls = privateFileURLs(for: scope)
        var failure: (any Error)?
        do {
            try await profilePhotoDiskCache.removeAllProfilePhotoData()
        } catch {
            failure = error
        }
        do {
            try await Self.clearMapTiles()
        } catch {
            failure = failure ?? error
        }
        let directoryFailure = Self.removeFiles(at: urls)
        if let failure = failure ?? directoryFailure { throw failure }
    }

    private func privateFileURLs(for scope: LocalPrivacyPurgeScope) -> [URL] {
        var urls = [
            FileDailyChallengeSnapshotCache.defaultDirectoryURL(),
            DailyAnswerMediaImageService.defaultDirectoryURL(),
            MemoryMediaImageDiskCache.defaultDirectoryURL(),
            VideoFileCache.defaultDirectoryURL(),
            historyArchive.directoryURL,
        ]
        // Videos and GIFs not sent yet are the person's own. A temporary access hide keeps them, so
        // the same send can go on later.
        if scope != .relationshipAccessHidden {
            VideoPreparation.invalidateTickets()
            urls += [
                PreparedVideo.outgoingMediaDirectoryURL(), VideoPreparation.workingDirectoryURL(),
                CallVideoMessage.directory,
            ]
        }
        if let containerURL = PaeoniaAppGroup.containerURL {
            urls.append(containerURL.appendingPathComponent(PaeoniaAppGroup.communicationPartnerAvatarPath))
        }
        if let partnerName = partnerNameNotifications.file { urls.append(partnerName) }
        // The stores invalidate writers and make a first deletion attempt. Retry
        // the same directories here, including if the app quit mid-purge.
        if let drawings = gameDrawingStore as? FileGameDrawingStore {
            urls += drawings.directoriesForPurge(keepingDrafts: scope == .relationshipAccessHidden)
        }
        if scope != .relationshipAccessHidden,
           let daily = dailyAnswerMediaDraftStore as? FileDailyAnswerMediaDraftStore {
            urls.append(daily.directoryURL)
        }
        return urls
    }

    private static func removeFiles(at urls: [URL]) -> (any Error)? {
        var failure: (any Error)?
        // fileExists also returns false for files the app cannot currently access.
        for url in urls {
            do {
                try FileManager.default.removeItem(at: url)
            } catch CocoaError.fileNoSuchFile {
                continue
            } catch {
                failure = failure ?? error
            }
        }
        return failure
    }

    /// The map tiles MapLibre kept on disk show the areas around both partners' places.
    @MainActor
    private static func clearMapTiles() async throws {
        try await MapTileCache.shared.clear()
    }

    nonisolated static func removeTemporaryVoiceFiles(in temporaryDirectory: URL) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: temporaryDirectory,
            includingPropertiesForKeys: nil
        ) else {
            return
        }

        for url in urls where url.lastPathComponent.hasPrefix("daily-voice-") {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
