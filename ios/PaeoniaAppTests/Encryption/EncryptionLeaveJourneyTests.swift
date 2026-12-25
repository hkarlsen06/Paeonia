// The purge below also runs the app's own shared caches, as after leaving. Only a simulator's
// throwaway test host may hold them, never a phone with a real person's app data.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// Bob leaves Alice on his phone. The server keeps naming the ended couple in his access
/// snapshot, while his device directory drops it, so his keys belong to no couple. He gets
/// the unpaired app back right away and after a relaunch, and only a real removal says
/// this phone was removed. A relationship purge locks the keys twice: first with the
/// offline approval, then again when it deletes sealed retries.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil))
struct EncryptionLeaveJourneyTests {
    // One journey: each step starts from what the previous one left on the phone.
    // swiftlint:disable:next function_body_length
    @Test func leavingOpensTheUnpairedAppAndARelaunchOpensItAgain() async throws {
        let phone = try LeavePhone()
        defer { phone.cleanUp() }
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        let bob = pair.bob.user
        let couple = try #require(await pair.server.state.couple)
        let link = ServerLink(phone: pair.bob, encryption: phone.encryption)
        let left = Self.left(bob, couple: couple)

        let model = try phone.model(owner: bob, access: [.pairedForFlowTest(ownerUserID: bob, coupleID: couple), left])
        await model.start()
        try #require(model.state == .paired)
        let access = phone.access(link, user: bob)
        await access.open(user: bob) { nil }
        try #require(model.keysOpen(access, for: bob))

        // Bob leaves. His directory feed reports it, the root resolves access and purges the
        // relationship, which locks the keys, and then the root checks the keys again.
        await Self.change(pair.server) { $0.couple = nil }
        await access.perform(.refresh)
        await model.refreshAfterPairingChange()
        await access.perform(.refresh)
        #expect(model.state == .unpaired)
        #expect(model.currentActiveCoupleID == couple)
        #expect(access.activeIdentity?.coupleID == nil)
        #expect(access.issue == nil)
        #expect(model.keysOpen(access, for: bob))

        // A relaunch purges the ended couple again. Its first lock drops the first check's
        // reply, and its second lock drops the reply of the check that follows.
        await model.syncService.stop()
        phone.encryption.lock()
        let relaunch = try phone.model(owner: bob, access: [left])
        let reopened = phone.access(link, user: bob)
        await link.hold.arm()
        let check = Task { await reopened.open(user: bob) { nil } }
        await link.hold.waitUntilHeld()
        await phone.sealing.arm()
        let launch = Task { await relaunch.start() }
        await phone.sealing.waitUntilHeld()
        await link.hold.arm()
        await link.hold.release()
        await link.hold.waitUntilHeld()
        await phone.sealing.release()
        await launch.value
        await link.hold.release()
        await check.value
        #expect(relaunch.state == .unpaired)
        #expect(reopened.issue == nil)
        #expect(relaunch.keysOpen(reopened, for: bob))

        // A purge that locks the keys after the check opened them leaves it reading ready.
        // The gate checks again, and does nothing while the keys are open.
        try phone.encryption.purge()
        #expect(!relaunch.keysOpen(reopened, for: bob))
        await reopened.reopenIfLocked()
        #expect(relaunch.keysOpen(reopened, for: bob))
        let checked = reopened.lastChecked
        await reopened.reopenIfLocked()
        #expect(reopened.lastChecked == checked)

        // Offline, a failed reopen leaves the check reading ready. The idle gate asks again,
        // and waits for a check that reaches the server instead of retrying in a loop.
        await link.network.setOffline(true)
        try phone.encryption.purge()
        await reopened.reopenIfLocked()
        #expect(reopened.needsConnection)
        let offlineCalls = await link.network.directoryCalls
        await reopened.reopenIfLocked()
        #expect(await link.network.directoryCalls == offlineCalls)
        await link.network.setOffline(false)
        await reopened.perform(.refresh)
        #expect(relaunch.keysOpen(reopened, for: bob))

        // A removal stays a removal, even when a purge interrupts the check that finds it.
        await Self.change(pair.server) { $0.people[bob] = Self.revokingDevices(of: $0.people[bob]) }
        await link.hold.arm()
        let removal = Task { await reopened.perform(.refresh) }
        await link.hold.waitUntilHeld()
        try phone.encryption.purge()
        await link.hold.release()
        _ = await removal.value
        #expect(reopened.issue == .revoked)
        #expect(reopened.state.phase == .unavailable)
        #expect(!relaunch.keysOpen(reopened, for: bob))
        #expect(throws: ContentProtectionError.locked) { try phone.encryption.requireIdentity() }
        await relaunch.syncService.stop()
    }

    /// Bob's phone still held a former couple when his keys for Alice opened. Deleting that couple's
    /// content locks them, and the check after it opens them again.
    @Test func deletingAFormerCouplesContentKeepsTheKeysForTheNextOne() async throws {
        let phone = try LeavePhone()
        defer { phone.cleanUp() }
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        let bob = pair.bob.user
        let couple = try #require(await pair.server.state.couple)
        phone.owners.ownerUserID = bob.uuidString
        phone.owners.heldCoupleID = UUID()
        let access = phone.access(ServerLink(phone: pair.bob, encryption: phone.encryption), user: bob)
        await access.open(user: bob) { nil }
        try #require(access.canOpen(user: bob, couple: couple))

        let model = try phone.model(owner: bob, access: [.pairedForFlowTest(ownerUserID: bob, coupleID: couple)])
        await model.start()
        #expect(model.state == .paired)
        #expect(phone.owners.heldCoupleID == couple)
        #expect(!model.keysOpen(access, for: bob))
        await access.perform(.refresh)
        #expect(model.keysOpen(access, for: bob))
        #expect(access.issue == nil)
        await model.syncService.stop()
    }

    /// What the server answers the person who left: the ended couple, with their member row left.
    private static func left(_ owner: UUID, couple: UUID) -> AccessRouteResolution {
        let paired = AccessSyncSnapshot.testPaired(ownerUserID: owner, coupleID: couple)
        let state = RemoteRelationshipState(
            coupleID: couple, relationshipStatus: .ended, memberStatus: .left, acceptedInvite: false,
            partnerUserID: UUID(), partnerAccountName: "Partner", partnerProfilePhotoAssetID: nil,
            startedOn: "2026-06-24", endedAt: Date(timeIntervalSince1970: 1_900_000_000), deleteAfter: nil,
            endedNoticeSeenAt: nil
        )
        let snapshot = RemoteAccessSnapshot(
            userEntitlement: paired.userEntitlement, coupleEntitlement: nil, relationshipState: state
        )
        return AccessRouteResolver().resolution(for: snapshot, hasPendingInvite: false)
    }

    private static func change(_ server: RestoreDirectory, _ edit: (inout RestoreSnapshot) -> Void) async {
        var snapshot = await server.state
        edit(&snapshot)
        await server.rewind(snapshot)
    }

    private static func revokingDevices(of person: EncryptionPerson?) -> EncryptionPerson? {
        guard let person else { return nil }
        let devices = person.devices.map { device in
            var removed = device
            removed.revokedAt = "2026-12-15T01:00:00.000Z"
            return removed
        }
        return EncryptionPerson(
            userID: person.userID, accounts: person.accounts, devices: devices, installation: person.installation
        )
    }
}

/// Bob's phone: one key store, approval file, purge ledger and local store across launches.
@MainActor
private final class LeavePhone {
    let root = URL.temporaryDirectory.appending(path: "EncryptionLeaveJourney-\(UUID().uuidString)")
    let suite = "EncryptionLeaveJourneyTests-\(UUID().uuidString)"
    let widgets = WidgetCanvasTestEnvironment()
    let encryption: PaeoniaEncryption
    let approvals: OfflineApprovalStore
    let records: PaeoniaLocalStore
    let owners = InMemoryRootDeviceOwnerStore()
    /// Holds a purge before it deletes sealed retries, the step that locks the keys again.
    let sealing = Hold()

    init() throws {
        encryption = PaeoniaEncryption(retries: ContentRetryStore(directory: root.appending(path: "SealedOperations")))
        approvals = OfflineApprovalStore(in: root)
        records = try PaeoniaLocalStore(inMemory: true)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: widgets.containerURL.deletingLastPathComponent())
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    func access(_ remote: ServerLink, user: UUID) -> EncryptionAccess {
        let vault = EncryptionVault(user: user, storage: remote.phone.storage)
        return EncryptionAccess(
            encryption: encryption, approvals: approvals,
            coordinator: EncryptionCoordinator(vault: vault, remote: remote, endOtherSignIns: {})
        )
    }

    func model(owner: UUID, access: [AccessRouteResolution]) throws -> RootViewModel {
        let defaults = try #require(UserDefaults(suiteName: suite))
        let purger = LocalPrivacyPurgeService(
            recordStore: SwiftDataLocalPrivacyRecordStore(container: records.container),
            privateContentPurger: HeldPurger(live: LiveLocalPrivateContentPurger(
                widgetSync: NoOpWidgetCanvasSync(), widgetCanvas: widgets.makeService(sharedDefaults: defaults),
                partnerAvatar: nil, dailyAnswerMediaCache: nil, memoryMediaCache: nil, videoFileCache: nil,
                profilePhotoCache: nil, temporaryDirectory: root, encryption: encryption, offlineApprovals: approvals,
                mediaUploads: EncryptedMediaUploadStore(directory: root.appending(path: "EncryptedMediaUploads")),
                webCache: .own
            ), sealing: sealing),
            entityIndex: FakeSpotlightIndex(),
            retryStore: UserDefaultsLocalPrivacyPurgeRetryStore(defaults: defaults),
            automaticallyRetry: false
        )
        let sync = PaeoniaSyncService(
            streams: [RecordingSyncStream(streamKey: .relationship)], stateStore: InMemorySyncStateRepository(),
            pendingOperationStore: InMemoryPendingSyncOperationRepository(), localPrivacyPurger: purger
        )
        let session = AuthSession.test(id: owner.uuidString, profileStatus: .complete)
        return RootViewModel(
            syncService: sync, authService: FlowAuthService(restoredSession: session, signInSession: session),
            accessRouteService: ScriptedAccessRouteService(access),
            accessSnapshotStore: InMemoryAccessSyncSnapshotRepository(),
            inviteStore: TestPairingInviteStore(), pairingCelebrationStore: TestPairingCelebrationStore(),
            systemSideEffects: NoOpRootSystemSideEffects(), deviceOwnerStore: owners,
            authProviderSessionIsActive: { true }
        )
    }
}

/// The test server as the phone's client sees it. Like `PaeoniaConvexClient`, it drops a
/// directory reply that overlaps a lock on this phone as revoked.
private nonisolated struct ServerLink: EncryptionRemote {
    let phone: RestorePhone
    let encryption: PaeoniaEncryption
    let hold = Hold()
    let network = Network()

    func directory() async throws -> EncryptionDirectory {
        let generation = encryption.accessGeneration
        try await network.call()
        await hold.passIfArmed()
        let directory = await phone.directory()
        guard encryption.accessGeneration == generation else { throw ContentProtectionError.revoked }
        return directory
    }

    func create(_ creation: VaultCreation) async { await phone.create(creation) }
    func replace(_ change: VaultReplacement) async throws { try await phone.replace(change) }
    func propose(_ epoch: RelationshipEpoch) async throws { try await phone.propose(epoch) }
    func accept(_ acceptance: EpochAcceptance) async throws { try await phone.accept(acceptance) }
    func restore(_ receipt: EpochRestoration) async throws { try await phone.restore(receipt) }
    func restoreArchives(_ repair: VaultRestoration) async throws { try await phone.restoreArchives(repair) }
    func request(_ proposal: DeviceProposal) throws -> EncryptionRequest { try phone.request(proposal) }
    func fetchRequest(_ id: UUID) throws -> EncryptionRequest { try phone.fetchRequest(id) }
    func releasedPage(_ id: UUID, cursor: String?) throws -> ReleasedPage { try phone.releasedPage(id, cursor: cursor) }
    func storePage(_ upload: HistoryUpload) throws { try phone.storePage(upload) }
    func historyPage(_ id: UUID, page: Int) throws -> Data { try phone.historyPage(id, page: page) }
    func acceptHistory(_ id: UUID, receipt: String) throws { try phone.acceptHistory(id, receipt: receipt) }
    func decline(_ id: UUID) throws { try phone.decline(id) }
    func approve(_ approval: DeviceApproval) throws { try phone.approve(approval) }
    func enroll(_ enrollment: DeviceEnrollment) throws { try phone.enroll(enrollment) }
}

/// The app's purge, held before it deletes sealed retries.
private nonisolated struct HeldPurger: LocalPrivateContentPurging {
    let live: LiveLocalPrivateContentPurger
    let sealing: Hold

    func purge(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) async {
        await live.purge(ownerUserID: ownerUserID, scope: scope)
    }

    func removePrivateFiles(
        _ group: LocalPrivateFileGroup, ownerUserID: UUID, scope: LocalPrivacyPurgeScope
    ) async throws {
        if group == .sealedOperations { await sealing.passIfArmed() }
        try await live.removePrivateFiles(group, ownerUserID: ownerUserID, scope: scope)
    }
}

/// Counts directory reads and fails them like a phone without a connection.
private actor Network {
    private(set) var directoryCalls = 0
    private var offline = false

    func setOffline(_ value: Bool) { offline = value }

    func call() throws {
        directoryCalls += 1
        if offline { throw URLError(.notConnectedToInternet) }
    }
}

/// Holds the next pass open until the test releases it.
private actor Hold {
    private var armed = false
    private var holding = false
    private var started: CheckedContinuation<Void, Never>?
    private var held: CheckedContinuation<Void, Never>?

    func arm() { armed = true }

    func passIfArmed() async {
        guard armed else { return }
        armed = false
        holding = true
        started?.resume()
        started = nil
        await withCheckedContinuation { held = $0 }
    }

    func waitUntilHeld() async {
        guard !holding else { return }
        await withCheckedContinuation { started = $0 }
    }

    func release() {
        holding = false
        held?.resume()
        held = nil
    }
}
#endif
