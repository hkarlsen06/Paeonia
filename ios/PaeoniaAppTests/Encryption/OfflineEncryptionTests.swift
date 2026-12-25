import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct OfflineEncryptionTests {
    struct Saved {
        let pair: RestorePair
        let vault: EncryptionVault
        let approved: EncryptionResolution
        let member: OfflineMembership
        let bytes: Data
        let when = Date(timeIntervalSince1970: 1_700_000_000)

        init() async throws {
            let pair = try await RestorePair()
            self.pair = pair
            _ = try await pair.confirm()
            approved = try await pair.alice.resolve()
            vault = EncryptionVault(user: pair.alice.user, storage: pair.alice.storage)
            let couple = try #require(approved.session?.identity.coupleID)
            member = OfflineMembership(owner: pair.alice.user, couple: couple, partner: pair.bob.user)
            bytes = try OfflineEncryption.seal(approved, checkedAt: when)
        }

        func reopen() throws -> OfflineEncryption {
            try OfflineEncryption.open(bytes, vault: vault, membership: member)
        }
    }

    @Test func onlyAnApprovedInstallationCanReadTheCachedPartnersNoteAfterRestart() async throws {
        let saved = try await Saved()
        let signer = PaeoniaEncryption.inMemory()
        signer.install(try await saved.pair.bob.ready())
        let note = ContentBinding("note", object: saved.member.partner.encryptionID, revision: UUID().encryptionID)
        let sealed = try signer.sealText("An offline note", for: note)
        let before = try saved.vault.storage.names(synchronized: false).sorted()
        let remote = await saved.pair.server.attempts

        let opened = try saved.reopen()
        #expect(opened.checkedAt == saved.when)
        let phone = PaeoniaEncryption.inMemory()
        phone.installOffline(opened.session)
        #expect(try phone.openText(sealed, for: note) == "An offline note")
        #expect(phone.isOffline)
        #expect(throws: ContentProtectionError.locked) { try phone.requireOnlineIdentity() }
        #expect(throws: ContentProtectionError.locked) { try phone.sealText("Later", for: note) }
        #expect(try saved.vault.storage.names(synchronized: false).sorted() == before)
        #expect(await saved.pair.server.attempts == remote)

        let generation = phone.accessGeneration
        phone.install(try #require(saved.approved.session))
        #expect(!phone.isOffline)
        #expect(try phone.requireOnlineIdentity() == opened.session.identity)
        #expect(phone.accessGeneration != generation)
    }

    @Test func theRecordMayNotCrossAnOwnerCoupleOrPartnerChange() async throws {
        let saved = try await Saved()
        let known = saved.member
        let others = [
            OfflineMembership(owner: UUID(), couple: known.couple, partner: known.partner),
            OfflineMembership(owner: known.owner, couple: UUID(), partner: known.partner),
            OfflineMembership(owner: known.owner, couple: known.couple, partner: UUID()),
        ]
        for other in others {
            #expect(throws: (any Error).self) {
                try OfflineEncryption.open(saved.bytes, vault: saved.vault, membership: other)
            }
        }
        let other = EncryptionVault(user: known.owner, storage: LifecycleStore())
        for name in try saved.vault.storage.names(synchronized: true) {
            let value = try #require(try saved.vault.storage.read(name, synchronized: true))
            try other.storage.insert(value, name: name, synchronized: true)
        }
        #expect(throws: (any Error).self) {
            try OfflineEncryption.open(saved.bytes, vault: other, membership: known)
        }
    }

    @Test func anEndedEpochOrNewerAccountPinDisallowsThePreviousSnapshot() async throws {
        let saved = try await Saved()
        let pin = try #require(try EncryptionPin.highest(saved.vault.pins(), for: saved.member.couple))
        try saved.vault.record(pin.retired(), synchronize: true)
        #expect(throws: ContentProtectionError.revoked) { try saved.reopen() }

        let rotated = try await Saved()
        _ = try await rotated.pair.alice.resolve(.rotate)
        #expect(throws: (any Error).self) { try rotated.reopen() }
    }

    @Test func aPreviouslyApprovedSessionCannotSaveARevokedInstallation() async throws {
        let saved = try await Saved()
        let previous = try #require(saved.approved.verifiedDirectory)
        let device = try #require(saved.approved.session?.identity.deviceID)
        var devices = previous.account.devices
        let index = try #require(devices.firstIndex { $0.id == device })
        devices[index].revokedAt = "2026-12-14T12:00:00.000Z"
        let owner = EncryptionPerson(
            userID: saved.member.owner, accounts: previous.account.accounts, devices: devices,
            installation: previous.account.installation
        )
        let updated = EncryptionDirectory(
            account: owner, partner: previous.partner, coupleID: previous.coupleID,
            epochs: previous.epochs, requests: []
        )
        let invalid = EncryptionResolution(
            saved.approved.state, session: saved.approved.session, verifiedDirectory: updated
        )
        #expect(throws: ContentProtectionError.revoked) {
            try OfflineEncryption.seal(invalid, checkedAt: saved.when)
        }
    }

    @Test func damagedProofOrUntrustedCheckTimeCannotOpenTheArchive() async throws {
        let saved = try await Saved()
        var record = try #require(JSONSerialization.jsonObject(with: saved.bytes) as? [String: String])
        #expect(Set(record.keys) == ["sealed", "signature"])
        var ciphertext = try #require(record["sealed"].flatMap { Data(base64Encoded: $0) })
        ciphertext[0] ^= 1
        record["sealed"] = ciphertext.base64EncodedString()
        let changed = try JSONSerialization.data(withJSONObject: record)
        #expect(throws: ContentProtectionError.invalidSignature) {
            try OfflineEncryption.open(changed, vault: saved.vault, membership: saved.member)
        }
        #expect(throws: ContentProtectionError.wrongContext) {
            try OfflineEncryption.open(
                saved.bytes, vault: saved.vault, membership: saved.member, now: saved.when.addingTimeInterval(-1)
            )
        }
    }
}

#if os(iOS)
@MainActor
extension OfflineEncryptionTests {
    @Test func cachePreparationMustSucceedBeforeInstallingKeysOrGrantingOfflineAccess() async throws {
        let saved = try await Saved()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OfflineApprovalStore(in: root)
        let keys = PaeoniaEncryption.inMemory()
        let access = EncryptionAccess(
            encryption: keys, approvals: store,
            coordinator: EncryptionCoordinator(vault: saved.vault, remote: saved.pair.alice)
        )
        let member = saved.member
        var attempts = 0
        await access.open(user: member.owner, prepareHistory: { device, state in
            attempts += 1
            #expect(device.coupleID == member.couple)
            #expect(state.historyAccess != nil)
            #expect(throws: ContentProtectionError.locked) { try keys.requireIdentity() }
            if attempts == 1 { throw CocoaError(.fileWriteNoPermission) }
        }) { member }
        #expect(!access.canOpen(user: member.owner, couple: member.couple))
        let offline = try disconnected(saved, store: OfflineApprovalStore(in: root))
        await offline.open(user: member.owner) { member }
        #expect(!offline.canReadOffline(member))
        await access.perform(.refresh)
        #expect(access.canOpen(user: member.owner, couple: member.couple))
        await access.perform(.refresh)
        #expect(attempts == 2)
    }

    @Test func disconnectedRestartOpensHistoryOnlyUntilSignOut() async throws {
        let saved = try await Saved()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OfflineApprovalStore(in: root)
        let online = EncryptionAccess(
            encryption: .inMemory(), approvals: store,
            coordinator: EncryptionCoordinator(vault: saved.vault, remote: saved.pair.alice)
        )
        let member = saved.member
        await online.open(user: member.owner) { member }
        try #require(online.canOpen(user: member.owner, couple: member.couple))
        let checked = try #require(online.lastChecked)

        let cached = try disconnected(saved, store: OfflineApprovalStore(in: root))
        await cached.open(user: member.owner) { member }
        #expect(cached.canReadOffline(member))
        #expect(!cached.canOpen(user: member.owner, couple: member.couple))
        #expect(cached.lastChecked == checked)
        #expect(cached.needsConnection)

        cached.close()
        #expect(!cached.canReadOffline(member))
        let fresh = try disconnected(saved, store: OfflineApprovalStore(in: root))
        await fresh.open(user: member.owner) { member }
        #expect(fresh.activeIdentity == nil)
        #expect(fresh.state.phase == .unavailable)
    }

    /// The letter somebody wrote while they waited has a card on Us, and Us opens without a connection.
    @Test func theWaitingLetterOpensOnUsWithoutAConnectionUntilTheKeysAreGone() async throws {
        let saved = try await Saved()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OfflineApprovalStore(in: root)
        try await store.save(saved.approved, checkedAt: saved.when, ifCurrent: store.generation)
        let member = saved.member
        let paired = AccessRouteResolution.pairedForFlowTest(
            ownerUserID: member.owner, coupleID: member.couple, partnerUserID: member.partner
        )
        let home = RootViewModel(
            syncService: TestPaeoniaSyncService(),
            authService: ClerkAuthService(gateway: FakeAuthGateway(
                remoteSession: .test(provider: .apple),
                profile: .test(userID: member.owner.uuidString, onboardingCompletedAt: .now)
            )),
            accessRouteService: ScriptedAccessRouteService([paired]),
            accessSnapshotStore: InMemoryAccessSyncSnapshotRepository(), inviteStore: TestPairingInviteStore(),
            pairingCelebrationStore: TestPairingCelebrationStore(), systemSideEffects: NoOpRootSystemSideEffects(),
            deviceOwnerStore: InMemoryRootDeviceOwnerStore(ownerUserID: member.owner.uuidString),
            authProviderSessionIsActive: { true }
        )
        home.applyAccessResolution(paired, for: .test(id: member.owner.uuidString, profileStatus: .complete))
        try #require(home.offlineMembership == member)
        let access = try disconnected(saved, store: store)
        #expect(!home.mayOpenWaitingLetter(keysAreOpen: false, access: access))

        await access.open(user: member.owner) { member }
        #expect(home.mayOpenWaitingLetter(keysAreOpen: false, access: access))
        // Nothing is sent until these open.
        #expect(!home.keysOpen(access, for: member.owner))

        access.close()
        #expect(!home.mayOpenWaitingLetter(keysAreOpen: false, access: access))
    }

    @Test func aPurgeDuringTheReadWinsOverBothTheReadAndAnEarlierSave() async throws {
        let saved = try await Saved()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OfflineApprovalStore(in: root)
        let ticket = store.generation
        try await store.save(saved.approved, checkedAt: saved.when, ifCurrent: ticket)
        let cached = try disconnected(saved, store: store)
        var validated = false
        await cached.open(user: saved.member.owner) {
            if validated { try? store.invalidate() }
            validated = true
            return saved.member
        }
        #expect(store.generation != ticket)
        #expect(cached.activeIdentity == nil)
        await #expect(throws: ContentProtectionError.revoked) {
            try await store.save(saved.approved, checkedAt: saved.when, ifCurrent: ticket)
        }
    }

    @Test func savedContentStaysOpenAfterATimeoutUntilMembershipIsLost() async throws {
        let saved = try await Saved()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OfflineApprovalStore(in: root)
        try await store.save(saved.approved, checkedAt: saved.when, ifCurrent: store.generation)
        let timedOut = try disconnected(saved, store: store, error: .timedOut)
        await timedOut.open(user: saved.member.owner) { saved.member }
        #expect(timedOut.canReadOffline(saved.member))
        #expect(!timedOut.canOpen(user: saved.member.owner, couple: saved.member.couple))
        #expect(timedOut.needsConnection)
        #expect(timedOut.issue == nil)
        let offline = try disconnected(saved, store: store)
        await offline.open(user: saved.member.owner) { saved.member }
        try #require(offline.canReadOffline(saved.member))
        offline.recheckMembership(nil)
        #expect(offline.activeIdentity == nil)
        let restart = try disconnected(saved, store: store)
        await restart.open(user: saved.member.owner) { saved.member }
        #expect(restart.activeIdentity == nil)
    }

    @Test func aDisplacedInstallationCannotStartRecoveryOrCollectNewDeliveriesFromCachedHistory() async throws {
        let saved = try await Saved()
        _ = try await saved.pair.alice.resolve(.rotate)
        let renewed = try await saved.pair.confirmRotation(by: saved.pair.alice)
        let approved = try await saved.pair.alice.resolve()
        try #require(approved.session?.identity.epochID == renewed.bob.identity.epochID)
        try #require(renewed.alice.identity.epochID != saved.approved.session?.identity.epochID)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OfflineApprovalStore(in: root)
        try await store.save(approved, checkedAt: saved.when, ifCurrent: store.generation)

        let keys = PaeoniaEncryption.inMemory()
        let requests = Mutex(0)
        let client = PaeoniaConvexClient(
            deploymentURL: try #require(URL(string: "https://offline.invalid")), encryption: keys
        ) {
            let first = requests.withLock { value in
                value += 1
                return value == 1
            }
            if first { throw URLError(.notConnectedToInternet) }
            throw ContentProtectionError.revoked
        }
        let remote = EncryptionGateway(client: client)
        let control = EncryptionCoordinator(vault: saved.vault, remote: remote)
        let cache = EncryptionAccess(encryption: keys, approvals: store, coordinator: control)
        await cache.open(user: saved.member.owner) { saved.member }
        try #require(cache.canReadOffline(saved.member))
        let choice = try await previousKeyOffer(saved)
        await cache.perform(.recoverEarlier(choice))
        #expect(cache.issue == .offline)
        #expect(throws: ContentProtectionError.locked) { try keys.readerProof(for: "letters:get_letters") }
        await #expect(throws: ContentProtectionError.locked) { try await remote.releasedPage(UUID(), cursor: nil) }
        #expect(requests.withLock { $0 } == 1)

        await cache.perform(.refresh)
        #expect(requests.withLock { $0 } == 2)
        #expect(cache.activeIdentity == nil)
        #expect(cache.issue == .revoked)
        let fresh = try disconnected(saved, store: OfflineApprovalStore(in: root))
        await fresh.open(user: saved.member.owner) { saved.member }
        #expect(fresh.activeIdentity == nil)
    }

    private func previousKeyOffer(_ saved: Saved) async throws -> EncryptionAccessState.EarlierKey {
        let replacement = RestorePhone(
            user: saved.member.owner, peer: saved.member.partner, server: saved.pair.server
        )
        _ = try await replacement.resolve(.startOver)
        let displaced = try await saved.pair.alice.resolve()
        #expect(displaced.session == nil)
        return try #require(displaced.state.earlierKey)
    }

    func disconnected(
        _ saved: Saved, store: OfflineApprovalStore, error: URLError.Code = .notConnectedToInternet
    ) throws -> EncryptionAccess {
        let keys = PaeoniaEncryption.inMemory()
        let client = PaeoniaConvexClient(
            deploymentURL: try #require(URL(string: "https://offline.invalid")), encryption: keys,
            tokenProvider: { throw URLError(error) }
        )
        let coordinator = EncryptionCoordinator(vault: saved.vault, remote: EncryptionGateway(client: client))
        return EncryptionAccess(encryption: keys, approvals: store, coordinator: coordinator)
    }
}
#endif

#if os(iOS)
extension OfflineEncryptionTests {
    @MainActor
    @Test func savedHomeRequiresTheSameClerkAccountDeviceOwnerAndAccessSnapshot() async throws {
        let owner = UUID()
        let phone = InMemoryRootDeviceOwnerStore(ownerUserID: owner.uuidString)
        let session = AuthSession.test(id: owner.uuidString, profileStatus: .complete)
        let remote = RemoteAuthSession.test(provider: .apple)
        let gateway = FakeAuthGateway(
            remoteSession: remote, profile: .test(userID: owner.uuidString, onboardingCompletedAt: Date())
        )
        let cache = FakeAuthSessionCache(session: session, accountID: remote.accountID)
        let snapshots = InMemoryAccessSyncSnapshotRepository()
        let saved = AccessSyncSnapshot.testPaired(ownerUserID: owner)
        try await snapshots.save(saved)
        let routes = ScriptedAccessRouteService([.pairedForFlowTest(ownerUserID: owner)])
        let model = RootViewModel(
            syncService: TestPaeoniaSyncService(),
            authService: ClerkAuthService(gateway: gateway, sessionCache: cache),
            accessRouteService: routes,
            accessSnapshotStore: snapshots, inviteStore: TestPairingInviteStore(),
            pairingCelebrationStore: TestPairingCelebrationStore(), systemSideEffects: NoOpRootSystemSideEffects(),
            deviceOwnerStore: phone, authProviderSessionIsActive: { true }
        )
        await model.showSavedLaunchPreview()
        let member = try #require(await model.confirmedOfflineMembership())
        #expect(member.owner == owner)
        #expect(member.partner == saved.relationshipState?.partnerUserID)
        phone.ownerUserID = UUID().uuidString
        #expect(await model.confirmedOfflineMembership() == nil)
        phone.ownerUserID = owner.uuidString
        await cache.save(session, accountID: "different-synthetic-account")
        #expect(await model.confirmedOfflineMembership() == nil)
        await cache.save(session, accountID: remote.accountID)
        try await snapshots.save(.testEnded(ownerUserID: owner, coupleID: member.couple))
        #expect(await model.confirmedOfflineMembership() == nil)
        #expect(await routes.callCount == 0)
    }
}
#endif
