// The live purge clears shared app caches. Exercise it only in a disposable simulator test host.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil))
struct EncryptionPurgeRetryTests {
    enum Retry: CaseIterable {
        case spotlightSameOwner, spotlightOtherOwner, blockedDraft
    }

    @Test(arguments: Retry.allCases)
    func interruptedSignOutOnlyFinishesWhatFailed(_ retry: Retry) async throws {
        let phone = try Phone()
        defer { phone.cleanUp() }
        let pair = EncryptionFixture.Pair()
        phone.encryption.install(pair.session(for: pair.alice))
        let oldExport = try DataExportWorkspace()
        let marker = try phone.makeDraft(blocked: retry == .blockedDraft)
        let index = FakeSpotlightIndex(indexed: ["old note"], failuresBeforeSuccess: retry == .blockedDraft ? 0 : 1)
        let first = try phone.purger(index: index)
        try #require(await first.purge(ownerUserID: pair.alice.id, scope: .departingUser) == .recordsPendingRetry)
        #expect(throws: ContentProtectionError.locked) { try phone.encryption.requireIdentity() }
        #expect(!FileManager.default.fileExists(atPath: oldExport.directory.path))
        if retry == .blockedDraft {
            try #require(FileManager.default.fileExists(atPath: marker.path))
            try phone.unblockDraft()
        } else {
            #expect(await index.indexed == ["old note"])
        }

        let next = retry == .spotlightOtherOwner ? pair.bob : pair.alice
        phone.encryption.install(pair.session(for: next))
        let operations = try await phone.stageWork(owner: next.id)
        let export = try DataExportWorkspace()
        let file = export.staging.appending(path: "part")
        try Data([8, 9]).write(to: file)
        let records = LocalPrivacyPurgeTests()
        try records.seedAllRecords(ownerUserID: next.id, in: ModelContext(phone.store.container))

        // A second service loads the persisted request, as on restart.
        let resumed = try phone.purger(index: index)
        #expect(await resumed.retryPendingPurges() == .completed)
        #expect(await index.indexed.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(try records.counts(ownerUserID: next.id, container: phone.store.container) == .fullySeeded)
        #expect(try Data(contentsOf: file) == Data([8, 9]))
        try phone.checkWork(operations)
    }

    enum Departure: CaseIterable {
        case signOut, deleteAccount, switchAccount
    }

    @Test(arguments: Departure.allCases)
    func leavingBeforeSyncHasStartedPurgesTheStoredOwner(_ departure: Departure) async throws {
        let phone = try Phone()
        defer { phone.cleanUp() }
        let owner = UUID(), next = UUID()
        let records = LocalPrivacyPurgeTests()
        try records.seedAllRecords(ownerUserID: owner, in: ModelContext(phone.store.container))
        try records.seedAllRecords(ownerUserID: next, in: ModelContext(phone.store.container))
        let model = try phone.model(owner: owner, access: ScriptedAccessRouteService([.unpairedForFlowTest]))
        await model.start(deferringSyncUntilLaunchCompletes: true)
        try #require(model.configuredSyncSession == nil)
        try #require(model.currentSession?.id == owner.uuidString)
        let oldExport = try DataExportWorkspace()
        switch departure {
        case .signOut: await model.signOut()
        case .deleteAccount: await model.deleteAccount(appleAuthorizationCode: nil)
        case .switchAccount:
            await model.apply(.limitedAuthenticated(.test(id: next.uuidString, profileStatus: .complete)))
        }
        let expected = departure == .switchAccount ? next.uuidString : nil
        #expect(model.currentSession?.id == expected)
        #expect(model.deviceOwnerStore.ownerUserID == expected)
        #expect(!FileManager.default.fileExists(atPath: oldExport.directory.path))
        #expect(try records.counts(ownerUserID: owner, container: phone.store.container) == .empty)
        #expect(try records.counts(ownerUserID: next, container: phone.store.container) == .fullySeeded)
    }

    @Test func personalExportSurvivesChecksForTheSameSeparationButNotAnotherLoss() async throws {
        let phone = try Phone()
        defer { phone.cleanUp() }
        let pair = EncryptionFixture.Pair()
        let owner = pair.alice.id
        let notice = endedNotice(owner: owner, couple: pair.couple)
        let access = ScriptedAccessRouteService([
            notice, notice, .unpairedForFlowTest, .pairedForFlowTest(ownerUserID: owner, coupleID: pair.couple), notice
        ])
        let model = try phone.model(owner: owner, access: access)
        await model.start()
        try #require(model.state == .relationshipEndedNotice)
        let export = try DataExportWorkspace()
        let part = export.staging.appending(path: "part")
        try Data([3, 4]).write(to: part)
        await model.refreshAfterPairingChange()
        await model.refreshAfterPairingChange()
        #expect(model.state == .unpaired)
        #expect(try Data(contentsOf: part) == Data([3, 4]))
        await model.refreshAfterPairingChange()
        try #require(model.state == .paired)
        await model.refreshAfterPairingChange()
        #expect(model.state == .relationshipEndedNotice)
        #expect(!FileManager.default.fileExists(atPath: part.path))
        await model.syncService.stop()
    }
}

private extension EncryptionPurgeRetryTests {
    func endedNotice(owner: UUID, couple: UUID) -> AccessRouteResolution {
        let ended = AccessSyncSnapshot.testEnded(ownerUserID: owner, coupleID: couple)
        return AccessRouteResolution(
            route: .relationshipEndedNotice,
            snapshot: AccessRouteSnapshot(
                userEntitlement: ended.userEntitlement, coupleEntitlement: nil,
                relationshipState: ended.relationshipState, hasPendingInvite: false
            )
        )
    }

    struct Work {
        let generation: UInt64
        let binding: ContentBinding
        let wire: String
        let file: URL
        let encrypted: Data
    }

    @MainActor
    final class Phone {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "EncryptionPurgeRetryTests.\(UUID())"
        let widgets = WidgetCanvasTestEnvironment()
        let store: PaeoniaLocalStore
        let encryption: PaeoniaEncryption
        let uploads: EncryptedMediaUploadStore
        let drafts: URL

        init() throws {
            store = try PaeoniaLocalStore(inMemory: true)
            encryption = PaeoniaEncryption(retries: ContentRetryStore(directory: root.appending(path: "seals")))
            uploads = EncryptedMediaUploadStore(directory: root.appending(path: "uploads"))
            drafts = root.appending(path: "daily")
        }

        func cleanUp() {
            try? unblockDraft()
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: widgets.containerURL.deletingLastPathComponent())
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }

        func makeDraft(blocked: Bool) throws -> URL {
            try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
            let marker = drafts.appending(path: "private")
            try Data([1]).write(to: marker)
            if blocked {
                try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: drafts.path)
            }
            return marker
        }

        func unblockDraft() throws {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: drafts.path)
        }

        func purger(index: FakeSpotlightIndex) throws -> LocalPrivacyPurgeService {
            let defaults = try #require(UserDefaults(suiteName: suite))
            return LocalPrivacyPurgeService(
                recordStore: SwiftDataLocalPrivacyRecordStore(container: store.container),
                privateContentPurger: LiveLocalPrivateContentPurger(
                    widgetSync: NoOpWidgetCanvasSync(), widgetCanvas: widgets.makeService(), partnerAvatar: nil,
                    dailyAnswerMediaCache: nil, memoryMediaCache: nil, videoFileCache: nil, profilePhotoCache: nil,
                    dailyAnswerMediaDraftStore: FileDailyAnswerMediaDraftStore(directoryURL: drafts),
                    temporaryDirectory: root, encryption: encryption,
                    offlineApprovals: OfflineApprovalStore(in: root), mediaUploads: uploads
                ),
                entityIndex: index, retryStore: UserDefaultsLocalPrivacyPurgeRetryStore(defaults: defaults),
                automaticallyRetry: false
            )
        }

        func model(owner: UUID, access: ScriptedAccessRouteService) throws -> RootViewModel {
            let sync = PaeoniaSyncService(
                streams: [RecordingSyncStream(streamKey: .relationship)], stateStore: InMemorySyncStateRepository(),
                pendingOperationStore: InMemoryPendingSyncOperationRepository(),
                localPrivacyPurger: try purger(index: FakeSpotlightIndex())
            )
            let session = AuthSession.test(id: owner.uuidString, profileStatus: .complete)
            return RootViewModel(
                syncService: sync, authService: FlowAuthService(restoredSession: session, signInSession: session),
                accessRouteService: access, accessSnapshotStore: InMemoryAccessSyncSnapshotRepository(),
                inviteStore: TestPairingInviteStore(), pairingCelebrationStore: TestPairingCelebrationStore(),
                systemSideEffects: NoOpRootSystemSideEffects()
            )
        }

        func stageWork(owner: UUID) async throws -> Work {
            let identity = try encryption.requireIdentity()
            let binding = ContentBinding("note", object: owner.encryptionID, revision: UUID().encryptionID)
            let wire = try encryption.sealText("Pending note", for: binding)
            let upload = MediaUpload.widgetDrawing(
                revisionID: UUID(), coupleID: identity.coupleID, pathContext: .widgetCanvas(UUID())
            )
            let context = try upload.context(for: .init(clientID: UUID(), clientSequence: 1), encryption: encryption)
            let prepared = try await uploads.prepare(
                Data([5, 6, 7]), metadata: upload.metadata, context: context, encryption: encryption
            )
            return Work(
                generation: encryption.accessGeneration, binding: binding, wire: wire, file: prepared.url,
                encrypted: try Data(contentsOf: prepared.url)
            )
        }

        func checkWork(_ work: Work) throws {
            #expect(encryption.accessGeneration == work.generation)
            #expect(try encryption.sealText("Pending note", for: work.binding) == work.wire)
            #expect(try Data(contentsOf: work.file) == work.encrypted)
        }
    }
}
#endif
