import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

struct LocalPrivacyPurgeTests {
    @Test func departingUserPurgeDeletesOnlyTheDepartingOwnersRecords() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let departingUserID = UUID()
        let remainingUserID = UUID()
        let context = ModelContext(store.container)
        try seedAllRecords(ownerUserID: departingUserID, in: context)
        try seedAllRecords(ownerUserID: remainingUserID, in: context)

        let purger = SwiftDataLocalPrivacyRecordStore(container: store.container)
        try await purger.purgeDepartingUser(ownerUserID: departingUserID)
        try await purger.purgeDepartingUser(ownerUserID: departingUserID)

        #expect(try counts(ownerUserID: departingUserID, container: store.container) == .empty)
        #expect(
            try counts(ownerUserID: remainingUserID, container: store.container)
                == .fullySeeded
        )
    }

    @Test(.timeLimit(.minutes(1))) func relationshipPurgeTellsOpenScreensTheirRowsAreGone() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let ownerUserID = UUID()
        try seedAllRecords(ownerUserID: ownerUserID, in: ModelContext(store.container))
        let changes = LocalStoreChanges.changes(in: .memories, .locationVisibility)

        try await SwiftDataLocalPrivacyRecordStore(container: store.container)
            .purgeRelationshipContent(ownerUserID: ownerUserID, clearAccessSnapshot: false)

        var iterator = changes.filter { $0.ownerUserID == ownerUserID }.makeAsyncIterator()
        let first = await iterator.next()?.domain
        let second = await iterator.next()?.domain
        #expect(Set([first, second]) == [.memories, .locationVisibility])
    }

    /// The hide keeps a queued sharing change, so it must keep the unconfirmed
    /// choice too. Dropping it let the server's older value show sharing as on.
    @Test func temporaryHideKeepsAnUnconfirmedSharingChoiceButPermanentLossDropsIt() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let ownerUserID = UUID()
        let key = LocalLocationVisibilitySnapshot.storageKey(ownerUserID: ownerUserID, coupleID: UUID())
        let ledger = PendingSharingChoiceLedger.shared
        ledger.withChoices { $0[key] = ViewerSharingChoice(isEnabled: false) }
        defer { ledger.removeChoices(ownerUserID: ownerUserID) }
        let purger = SwiftDataLocalPrivacyRecordStore(container: store.container)

        try await purger.hideRelationshipAccess(ownerUserID: ownerUserID)
        #expect(ledger.withChoices { $0[key] } == ViewerSharingChoice(isEnabled: false))

        try await purger.purgeRelationshipContent(ownerUserID: ownerUserID, clearAccessSnapshot: false)
        #expect(ledger.withChoices { $0[key] } == nil)
    }

    @Test func temporaryHidePreservesOwnedContentButPermanentLossPurgesIt() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let ownerUserID = UUID()
        let context = ModelContext(store.container)
        try seedAllRecords(ownerUserID: ownerUserID, in: context)
        let purger = SwiftDataLocalPrivacyRecordStore(container: store.container)

        try await purger.hideRelationshipAccess(ownerUserID: ownerUserID)
        try await purger.hideRelationshipAccess(ownerUserID: ownerUserID)

        #expect(
            try counts(ownerUserID: ownerUserID, container: store.container)
                == .afterHide
        )

        try await purger.purgeRelationshipContent(
            ownerUserID: ownerUserID,
            clearAccessSnapshot: false
        )
        try await purger.purgeRelationshipContent(
            ownerUserID: ownerUserID,
            clearAccessSnapshot: false
        )

        #expect(
            try counts(ownerUserID: ownerUserID, container: store.container)
                == .afterContentPurge
        )

        try await purger.purgeRelationshipContent(
            ownerUserID: ownerUserID,
            clearAccessSnapshot: true
        )

        #expect(
            try counts(ownerUserID: ownerUserID, container: store.container)
                == .afterFullPurge
        )
    }

    @Test func recordDeletionFailureIsDurableAndPrivateFilesStillPurge() async throws {
        let ownerUserID = UUID()
        let filePurger = RecordingPrivateContentPurger()
        let recordStore = ScriptedLocalPrivacyRecordStore(failuresBeforeSuccess: 1)
        let retryStore = InMemoryLocalPrivacyPurgeRetryStore()
        let purger = LocalPrivacyPurgeService(
            recordStore: recordStore,
            privateContentPurger: filePurger,
            entityIndex: FakeSpotlightIndex(),
            retryStore: retryStore,
            automaticallyRetry: false
        )

        let firstResult = await purger.purge(
            ownerUserID: ownerUserID,
            scope: .departingUser
        )

        #expect(firstResult == .recordsPendingRetry)
        #expect(await retryStore.request(for: ownerUserID)?.pending == [.records: .departingUser])

        #expect(
            await filePurger.calls == [
                PrivacyFilePurgeCall(ownerUserID: ownerUserID, scope: .departingUser)
            ]
        )

        let retryResult = await purger.retryPendingPurges()

        #expect(retryResult == .completed)
        #expect(await retryStore.request(for: ownerUserID) == nil)
        #expect(await recordStore.calls == [.departingUser, .departingUser])
        // Record retries must not repeat already-completed file/App Group cleanup.
        #expect(await filePurger.calls.count == 1)
    }

    @Test func privateFilesThatFailToDeleteKeepThePurgeQueuedUntilARetryDeletesThem() async throws {
        let ownerUserID = UUID()
        let filePurger = FlakyPrivateFilePurger(failuresBeforeSuccess: 1)
        let retryStore = InMemoryLocalPrivacyPurgeRetryStore()
        let purger = LocalPrivacyPurgeService(
            recordStore: ScriptedLocalPrivacyRecordStore(failuresBeforeSuccess: 0),
            privateContentPurger: filePurger,
            entityIndex: FakeSpotlightIndex(),
            retryStore: retryStore,
            automaticallyRetry: false
        )

        #expect(await purger.purge(ownerUserID: ownerUserID, scope: .departingUser) == .recordsPendingRetry)
        #expect(await retryStore.request(for: ownerUserID) != nil)
        #expect(await filePurger.removedFiles == false)

        #expect(await purger.retryPendingPurges() == .completed)
        #expect(await retryStore.request(for: ownerUserID) == nil)
        #expect(await filePurger.removedFiles)
    }

    @Test func pendingBroaderPurgeCannotBeReplacedByLaterNarrowerScope() async throws {
        let ownerUserID = UUID()
        let recordStore = ScriptedLocalPrivacyRecordStore(failuresBeforeSuccess: 2)
        let retryStore = InMemoryLocalPrivacyPurgeRetryStore()
        let purger = LocalPrivacyPurgeService(
            recordStore: recordStore,
            privateContentPurger: RecordingPrivateContentPurger(),
            entityIndex: FakeSpotlightIndex(),
            retryStore: retryStore,
            automaticallyRetry: false
        )

        #expect(
            await purger.purge(ownerUserID: ownerUserID, scope: .departingUser)
                == .recordsPendingRetry
        )
        #expect(
            await purger.purge(ownerUserID: ownerUserID, scope: .relationshipAccessHidden)
                == .recordsPendingRetry
        )

        #expect(await purger.retryPendingPurges() == .completed)

        #expect(await retryStore.request(for: ownerUserID) == nil)
        #expect(
            await recordStore.calls == [
                .departingUser,
                .departingUser,
                .departingUser
            ]
        )
    }

    @Test func permanentPurgeMergesAccessSnapshotRequirement() async throws {
        let suiteName = "LocalPrivacyPurgeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let ownerUserID = UUID()
        let retryStore = UserDefaultsLocalPrivacyPurgeRetryStore(defaults: defaults)

        try await retryStore.enqueue(
            LocalPrivacyPurgeRequest(
                ownerUserID: ownerUserID,
                scope: .relationshipContentPurged(clearAccessSnapshot: false)
            )
        )
        try await retryStore.enqueue(
            LocalPrivacyPurgeRequest(
                ownerUserID: ownerUserID,
                scope: .relationshipContentPurged(clearAccessSnapshot: true)
            )
        )

        let queued = try #require(try await retryStore.request(for: ownerUserID))
        #expect(queued.pending[.records] == .relationshipContentPurged(clearAccessSnapshot: true))
    }

    @Test func userDefaultsRetryLedgerSurvivesStoreRecreation() async throws {
        let suiteName = "LocalPrivacyPurgeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let ownerUserID = UUID()
        let request = LocalPrivacyPurgeRequest(
            ownerUserID: ownerUserID,
            scope: .relationshipContentPurged(clearAccessSnapshot: true)
        )

        let firstStore = UserDefaultsLocalPrivacyPurgeRetryStore(defaults: defaults)
        try await firstStore.enqueue(request)

        let recreatedStore = UserDefaultsLocalPrivacyPurgeRetryStore(defaults: defaults)
        #expect(try await recreatedStore.request(for: ownerUserID) == request)

        try await recreatedStore.replace(request, with: nil)
        #expect(try await recreatedStore.pendingRequests().isEmpty)
    }

    @Test func inMemoryRetrySurvivesLedgerWriteFailureForCurrentLaunch() async {
        let ownerUserID = UUID()
        let recordStore = ScriptedLocalPrivacyRecordStore(failuresBeforeSuccess: 1)
        let purger = LocalPrivacyPurgeService(
            recordStore: recordStore,
            privateContentPurger: RecordingPrivateContentPurger(),
            entityIndex: FakeSpotlightIndex(),
            retryStore: FailingLocalPrivacyPurgeRetryStore(),
            automaticallyRetry: false
        )

        #expect(
            await purger.purge(ownerUserID: ownerUserID, scope: .departingUser)
                == .recordsFailedWithoutDurableRetry
        )
        #expect(await purger.retryPendingPurges() == .recordsPendingRetry)
        #expect(await recordStore.calls == [.departingUser, .departingUser])
    }

    /// Sign-out and account deletion purge as `.departingUser`. Losing the
    /// relationship purges with one of the other three scopes.
    static let everyPurgeScope: [LocalPrivacyPurgeScope] = [
        .departingUser,
        .relationshipContentPurged(clearAccessSnapshot: true),
        .relationshipContentPurged(clearAccessSnapshot: false),
        .relationshipAccessHidden,
    ]
}

/// The real purge service and file purger, with the widget files and memory photos
/// in temporary directories. The other caches are the app's own, as at sign-out.
struct LivePurgeFixture {
    let localStore: PaeoniaLocalStore
    let purger: LocalPrivacyPurgeService
    let contents: LiveLocalPrivateContentPurger
    let ledger = InMemoryLocalPrivacyPurgeRetryStore()

    init(widgetCanvas: WidgetCanvasService, memoryMediaURL: URL,
         dailyDrafts: any DailyAnswerMediaDraftStoring = FileDailyAnswerMediaDraftStore.live(),
         chats: any ThreadChatCaching = FileThreadChatCache.shared,
         stories: any StoriesCaching = FileStoriesCache.shared,
         drawings: any GameDrawingStoring = FileGameDrawingStore.shared,
         guessMySpotPhotos: any GuessMySpotPhotoStoring = FileGuessMySpotPhotoStore.shared,
         storyChain: any StoryChainCaching = FileStoryChainCache.shared,
         mindMeld: any MindMeldCaching = FileMindMeldCache.shared,
         consensio: any ConsensioCaching = FileConsensioCache.shared,
         guessMySpot: any GuessMySpotCaching = FileGuessMySpotCache.shared,
         piccante: PiccanteCache = .shared,
         mailCache: any MailCaching = FileMailCache.shared,
         visitsCache: any VisitsCaching = FileVisitsCache.shared,
         recapCache: any RecapCaching = FileRecapCache.shared,
         historyArchive: HistoryArchive = .shared,
         partnerNameNotifications: PartnerNameNotifications = .shared,
         waitingLetters: any WaitingLetterStoring = WaitingLetterStore.shared,
         forgetPartnerContact: @escaping @Sendable () async -> Void = PartnerContact.forget,
         mediaUploads: any OutgoingFilesClearing = OutgoingFiles.shared, webCache: URLCache = .own,
         shareMenu: ShareMenuStore = .live) throws {
        let client = PaeoniaConvexClient(
            deploymentURL: try #require(URL(string: "https://privacy-purge.invalid")),
            session: URLSession(configuration: .ephemeral),
            tokenProvider: { nil }
        )
        localStore = try PaeoniaLocalStore(inMemory: true)
        contents = LiveLocalPrivateContentPurger(
            widgetSync: NoOpWidgetCanvasSync(),
            widgetCanvas: widgetCanvas,
            partnerAvatar: nil,
            dailyAnswerMediaCache: nil,
            memoryMediaCache: MemoryMediaImageService(client: client, directoryURL: memoryMediaURL),
            profilePhotoCache: nil,
            dailyAnswerMediaDraftStore: dailyDrafts,
            threadChatCache: chats,
            storyChainCache: storyChain,
            gameDrawingStore: drawings,
            mindMeldCache: mindMeld,
            consensioCache: consensio,
            guessMySpotCache: guessMySpot,
            guessMySpotPhotos: guessMySpotPhotos,
            piccanteCache: piccante,
            visitsCache: visitsCache,
            storiesCache: stories,
            mailCache: mailCache,
            recapCache: recapCache,
            historyArchive: historyArchive,
            partnerNameNotifications: partnerNameNotifications, mediaUploads: mediaUploads,
            waitingLetters: waitingLetters,
            forgetPartnerContact: forgetPartnerContact,
            webCache: webCache,
            shareMenu: shareMenu
        )
        purger = LocalPrivacyPurgeService(
            recordStore: SwiftDataLocalPrivacyRecordStore(container: localStore.container),
            privateContentPurger: contents,
            entityIndex: FakeSpotlightIndex(),
            retryStore: ledger,
            automaticallyRetry: false
        )
    }
}

extension URLCache {
    /// Suites that purge run at the same time. In the system's cache they would empty what
    /// `everyPurgeRemovesPrivateResponsesFromTheSystemWebCache` just put there.
    static var own: URLCache {
        URLCache(
            memoryCapacity: 0, diskCapacity: 0,
            directory: .temporaryDirectory.appending(path: "WebCache-\(UUID().uuidString)")
        )
    }
}

private enum LocalPrivacyTestError: Error {
    case simulatedFailure
}

private actor ScriptedLocalPrivacyRecordStore: LocalPrivacyRecordPurging {
    private(set) var calls: [LocalPrivacyPurgeScope] = []
    private var failuresRemaining: Int

    init(failuresBeforeSuccess: Int) {
        failuresRemaining = failuresBeforeSuccess
    }

    func purgeDepartingUser(ownerUserID _: UUID) throws {
        try record(.departingUser)
    }

    func hideRelationshipAccess(ownerUserID _: UUID) throws {
        try record(.relationshipAccessHidden)
    }

    func purgeRelationshipContent(
        ownerUserID _: UUID,
        clearAccessSnapshot: Bool
    ) throws {
        try record(.relationshipContentPurged(clearAccessSnapshot: clearAccessSnapshot))
    }

    private func record(_ scope: LocalPrivacyPurgeScope) throws {
        calls.append(scope)
        guard failuresRemaining > 0 else {
            return
        }
        failuresRemaining -= 1
        throw LocalPrivacyTestError.simulatedFailure
    }
}

actor InMemoryLocalPrivacyPurgeRetryStore {
    private var requests: [UUID: LocalPrivacyPurgeRequest] = [:]

    func enqueue(_ request: LocalPrivacyPurgeRequest) -> LocalPrivacyPurgeRequest {
        let queued = requests[request.ownerUserID]?.merging(request) ?? request
        requests[request.ownerUserID] = queued
        return queued
    }

    func pendingRequests() -> [LocalPrivacyPurgeRequest] {
        Array(requests.values)
    }

    func request(for ownerUserID: UUID) -> LocalPrivacyPurgeRequest? {
        requests[ownerUserID]
    }

    func replace(_ request: LocalPrivacyPurgeRequest, with remaining: LocalPrivacyPurgeRequest?) {
        guard requests[request.ownerUserID] == request else { return }
        requests[request.ownerUserID] = remaining
    }
}

extension InMemoryLocalPrivacyPurgeRetryStore: LocalPrivacyPurgeRetryStoring {}

private actor FailingLocalPrivacyPurgeRetryStore {
    func enqueue(_ request: LocalPrivacyPurgeRequest) throws -> LocalPrivacyPurgeRequest {
        throw LocalPrivacyTestError.simulatedFailure
    }

    func pendingRequests() throws -> [LocalPrivacyPurgeRequest] {
        throw LocalPrivacyTestError.simulatedFailure
    }

    func request(for ownerUserID: UUID) throws -> LocalPrivacyPurgeRequest? {
        throw LocalPrivacyTestError.simulatedFailure
    }

    func replace(_ request: LocalPrivacyPurgeRequest, with remaining: LocalPrivacyPurgeRequest?) throws {
        throw LocalPrivacyTestError.simulatedFailure
    }
}

extension FailingLocalPrivacyPurgeRetryStore: LocalPrivacyPurgeRetryStoring {}

private struct PrivacyFilePurgeCall: Equatable, Sendable {
    let ownerUserID: UUID
    let scope: LocalPrivacyPurgeScope
}

private actor RecordingPrivateContentPurger: LocalPrivateContentPurging {
    private(set) var calls: [PrivacyFilePurgeCall] = []

    func purge(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) {
        calls.append(PrivacyFilePurgeCall(ownerUserID: ownerUserID, scope: scope))
    }

    func removePrivateFiles(_: LocalPrivateFileGroup, ownerUserID _: UUID, scope _: LocalPrivacyPurgeScope) {}
}

private actor FlakyPrivateFilePurger: LocalPrivateContentPurging {
    private var failuresRemaining: Int
    private(set) var removedFiles = false

    init(failuresBeforeSuccess: Int) {
        failuresRemaining = failuresBeforeSuccess
    }

    func purge(ownerUserID _: UUID, scope _: LocalPrivacyPurgeScope) {}

    func removePrivateFiles(
        _ group: LocalPrivateFileGroup, ownerUserID _: UUID, scope _: LocalPrivacyPurgeScope
    ) throws {
        guard group == .caches else { return }
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw CocoaError(.fileWriteNoPermission)
        }
        removedFiles = true
    }
}
