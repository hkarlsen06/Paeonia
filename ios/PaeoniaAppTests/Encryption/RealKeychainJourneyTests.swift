import CryptoKit
import Foundation
import Security
import Synchronization
import Testing
@testable import PaeoniaApp

extension RealKeychainTests {
    @MainActor @Test func anUnpairedInstallationCanDeferAndReturnWithoutSendingTheNewKey() async throws {
        let pair = try KeychainPair(sharedNamespace: true)
        defer { pair.clean() }
        let phone = pair.owner.phone
        await phone.server.rewind(RestoreSnapshot(couple: nil))
        let root = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        func access() throws -> EncryptionAccess {
            try EncryptionAccess(
                encryption: .inMemory(), approvals: OfflineApprovalStore(in: root),
                coordinator: pair.first.coordinator(pair.owner)
            )
        }
        let first = try access()
        await first.open(user: phone.user) { nil }
        await first.perform(.create)
        let initial = try #require(first.activeIdentity?.deviceID)
        try #require(first.canOpen(user: phone.user, couple: nil))
        await first.perform(.rotate)
        let device = try #require(first.state.cloudRecoveryOffer)
        try #require(device != initial)
        #expect(first.state.phase == .ready)
        #expect(!first.canOpen(user: phone.user, couple: nil))
        try await verifyLockAndDefer(first, device: device, previous: initial)
        #expect(first.canOpen(user: phone.user, couple: nil))
        first.close()

        let second = try access()
        defer { second.close() }
        await second.open(user: phone.user) { nil }
        #expect(second.state.rotationRecovery == .later(device))
        try #require(second.canOpen(user: phone.user, couple: nil))
        try await verifySaveFromSettings(second, in: pair, device: device, previous: initial)
    }

    @MainActor
    private func verifyLockAndDefer(_ access: EncryptionAccess, device: UUID, previous: UUID) async throws {
        let model = EncryptionScreenModel(access: access)
        #expect(model.deviceChange == .signedOutOthers(device))
        model.deferCloudRecovery(previous)
        #expect(access.state.cloudRecoveryOffer == device)
        access.requireRefresh()
        #expect(access.state.cloudRecoveryOffer == nil)
        #expect(access.state.phase == .unavailable)
        await access.perform(.refresh)
        try #require(access.state.cloudRecoveryOffer == device)
        #expect(access.deviceChange == nil)
        model.deferCloudRecovery(device)
    }

    @MainActor
    private func verifySaveFromSettings(
        _ second: EncryptionAccess, in pair: KeychainPair, device: UUID, previous: UUID
    ) async throws {
        let settings = EncryptionScreenModel(access: second)
        #expect(settings.keySavedHere(device) == false)
        #expect(settings.keySavedHere(previous) == nil)
        let before = try await pair.replacement.open(pair.owner)
        #expect(before.state.phase == .recovery(partnerAvailable: false))
        await settings.perform(.enableCloudRecovery(device: device))
        #expect(settings.keySavedHere(device) == true)
        #expect(second.state.rotationRecovery == nil)
        let fresh = try await pair.replacement.open(pair.owner)
        #expect(fresh.state.phase == .ready)
        #expect(try #require(fresh.session).identity.deviceID != device)
    }

    /// Exercise the real storage layer with fresh credentials on one installation.
    /// The directory is local. This checks the sync namespace, not delivery to
    /// another Apple device, which requires a separate physical test.
    @Test func twoAccountsCanTakeTurnsOnOnePhoneAndRecoverAfterReinstall() async throws {
        let first = UUID(), second = UUID(), installation = UUID()
        let deployment = try #require(URL(string: "https://\(UUID().encryptionID).invalid/"))
        let server = RestoreDirectory()
        let board = ApprovalBoard(server: server)
        let left = try JourneyStore(first, deployment, installation)
        let right = try JourneyStore(second, deployment, installation)
        let fresh = try JourneyStore(first, deployment, UUID())
        defer {
            fresh.clean()
            right.clean()
            left.clean()
        }
        let alice = ApprovingPhone(phone: RestorePhone(user: first, peer: second, server: server), board: board)
        let bob = ApprovingPhone(phone: RestorePhone(user: second, peer: first, server: server), board: board)

        _ = try await left.open(alice, .create)
        let join = try await right.open(bob, .create)
        guard case .verify(let secondCode) = join.state.phase,
              case .verify(let firstCode) = try await left.open(alice).state.phase else {
            Issue.record("A new pair needs both codes")
            return
        }
        guard case .awaitingConfirmation = try await left.open(alice, .verify(code: secondCode)).state.phase else {
            Issue.record("One direction of verification must not unlock the pair")
            return
        }
        _ = try await right.open(bob, .verify(code: firstCode))
        let sender = try await left.session(alice)
        let partner = try await right.session(bob)
        #expect(sender.identity.deviceID != partner.identity.deviceID)
        let (own, personal) = try checkPrivacy(sender, partner, owner: first)
        let reopened = try await left.session(alice)
        #expect(reopened.identity == sender.identity)
        try await verifyReinstall(fresh, alice, reopened, own, personal)
    }

    private func checkPrivacy(
        _ sender: EncryptionSession, _ partner: EncryptionSession, owner first: UUID
    ) throws -> (ContentBinding, String) {
        let keys = PaeoniaEncryption.inMemory()
        keys.install(sender)
        let note = ContentBinding("note", object: first.encryptionID, revision: UUID().encryptionID)
        let own = ContentBinding("profile_name", object: first.encryptionID,
                                 revision: UUID().encryptionID, audience: .personal)
        let shared = try keys.sealText("synthetic note", for: note)
        let personal = try keys.sealText("synthetic profile", for: own)
        keys.lock()
        #expect(throws: ContentProtectionError.locked) { try keys.openText(shared, for: note) }
        keys.install(partner)
        #expect(try keys.openText(shared, for: note, author: first) == "synthetic note")
        #expect(throws: ContentProtectionError.self) { try keys.openText(personal, for: own, author: first) }
        keys.lock()
        return (own, personal)
    }

    private func verifyReinstall(
        _ storage: JourneyStore, _ account: ApprovingPhone, _ current: EncryptionSession,
        _ own: ContentBinding, _ personal: String
    ) async throws {
        #expect(try storage.names(synchronized: false).isEmpty)
        let restored = try await storage.session(account)
        #expect(restored.identity.deviceID != current.identity.deviceID)
        #expect(restored.identity.epochID == current.identity.epochID)
        let keys = PaeoniaEncryption.inMemory()
        keys.install(restored)
        #expect(try keys.openText(personal, for: own, author: account.phone.user) == "synthetic profile")
        keys.lock()
        let again = try await storage.session(account)
        #expect(again.identity.deviceID == restored.identity.deviceID)
    }
}

extension RealKeychainTests {
    @Test func anApprovedInstallationCanRemoveTheLostOneAndKeepEarlierContent() async throws {
        let pair = try KeychainPair(sharedNamespace: true)
        defer { pair.clean() }
        let original = try await pair.create()
        let partner = try await pair.peer.session(pair.partner)
        let (own, personal) = try checkPrivacy(original, partner, owner: pair.owner.phone.user)
        let extra = try await pair.replacement.session(pair.owner)
        try #require(extra.identity.deviceID != original.identity.deviceID)
        try #require(extra.archiveID == original.archiveID)

        let rotating = try pair.replacement.coordinator(pair.owner)
        guard case .verify = try await rotating.resolve(.rotate).state.phase else { throw RestoreError.unexpected }
        let current = try await pair.confirm(pair.replacement)
        #expect(current.archiveID != original.archiveID)
        #expect(current.identity.epochID != original.identity.epochID)
        #expect(current.signers[original.identity.deviceID]?.retired == true)
        let lost = try await pair.first.open(pair.owner)
        #expect(lost.session == nil)
        #expect(lost.state.earlierKey == nil)
        #expect(lost.state.phase == .recovery(partnerAvailable: true))
        #expect(try pair.replacement.read("secret." + current.archiveID.encryptionID, synchronized: true) == nil)

        let keys = PaeoniaEncryption.inMemory()
        let note = ContentBinding("note", object: pair.partner.phone.user.encryptionID, revision: UUID().encryptionID)
        keys.install(try await pair.peer.session(pair.partner))
        let future = try keys.sealText("new message", for: note)
        keys.install(try await pair.replacement.session(pair.owner))
        #expect(try keys.openText(personal, for: own) == "synthetic profile")
        #expect(try keys.openText(future, for: note) == "new message")
        keys.install(original)
        #expect(throws: ContentProtectionError.missingKey) { try keys.openText(future, for: note) }
    }

    @Test func onlyTheCurrentInstallationCanSaveItsRotatedKeyForAReinstall() async throws {
        let pair = try KeychainPair(sharedNamespace: true)
        defer { pair.clean() }
        let original = try await pair.create()
        let oldDecision = EncryptionAction.enableCloudRecovery(device: original.identity.deviceID)
        let rotated = try await pair.first.open(pair.owner, .rotate)
        guard case .awaitingConfirmation(let currentCode) = rotated.state.phase else {
            throw RestoreError.unexpected
        }
        #expect(rotated.state.automaticCheck == .continuity)
        guard case .verify = try await pair.peer.open(pair.partner).state.phase else {
            throw RestoreError.unexpected
        }
        _ = try await pair.peer.open(pair.partner, .verify(code: currentCode))
        let current = try await pair.first.session(pair.owner)
        #expect(try await pair.peer.session(pair.partner).identity.epochID == current.identity.epochID)
        let name = "secret." + current.archiveID.encryptionID
        try #require(current.identity.deviceID != original.identity.deviceID)
        try #require(try pair.first.read(name, synchronized: false) != nil)
        await #expect(throws: ContentProtectionError.staleRevision) {
            try await pair.first.open(pair.owner, oldDecision)
        }
        #expect(try pair.first.read(name, synchronized: true) == nil)
        let waiting = try await pair.replacement.open(pair.owner)
        #expect(waiting.session == nil)
        #expect(waiting.state.phase == .recovery(partnerAvailable: true))

        let decision = EncryptionAction.enableCloudRecovery(device: current.identity.deviceID)
        let saved = try await pair.first.open(pair.owner, decision)
        #expect(saved.state.cloudRecoveryEnabled)
        try #require(try pair.replacement.read(name, synchronized: true) != nil)
        let recovered = try await pair.replacement.session(pair.owner)
        #expect(recovered.identity.deviceID != current.identity.deviceID)
        #expect(recovered.archiveID == current.archiveID)
        #expect(recovered.identity.epochID == current.identity.epochID)
        #expect(recovered.archives == current.archives)
    }

    @Test func anExistingPhoneRestoresPersonalHistoryWithoutASynchronizedKey() async throws {
        let pair = try KeychainPair(sharedNamespace: false)
        defer { pair.clean() }
        let original = try await pair.create()
        let partner = try await pair.peer.session(pair.partner)
        let (own, personal) = try checkPrivacy(original, partner, owner: pair.owner.phone.user)
        let requester = try pair.replacement.coordinator(pair.owner)
        try await pair.approve(requester, scope: .personal)
        let unlocked = try await requester.resolve()
        #expect(unlocked.state.phase == .ready)
        #expect(!unlocked.state.cloudRecoveryEnabled)
        let restored = try await pair.replacement.session(pair.owner)
        #expect(restored.identity.deviceID != original.identity.deviceID)
        #expect(restored.identity.epochID == original.identity.epochID)
        #expect(restored.archiveID == original.archiveID)
        #expect(try pair.replacement.names(synchronized: true).isEmpty)
        let keys = PaeoniaEncryption.inMemory()
        keys.install(restored)
        #expect(try keys.openText(personal, for: own) == "synthetic profile")
        #expect(try await pair.first.session(pair.owner).identity == original.identity)
    }

    @Test func partnerRecoverySurvivesTwoInterruptionsAndKeepsTheGrantNarrow() async throws {
        let pair = try KeychainPair(sharedNamespace: false)
        defer { pair.clean() }
        let original = try await pair.create()
        let partner = try await pair.peer.session(pair.partner)
        let (own, personal) = try checkPrivacy(original, partner, owner: pair.owner.phone.user)
        let keys = PaeoniaEncryption.inMemory()
        keys.install(partner)
        let shown = ContentBinding("letter_body", object: UUID().encryptionID,
                                   revision: UUID().encryptionID, audience: .gated)
        let waiting = ContentBinding("letter_body", object: UUID().encryptionID,
                                     revision: UUID().encryptionID, audience: .gated)
        let hidden = ContentBinding("mind_meld_word", object: UUID().encryptionID,
                                    revision: UUID().encryptionID, audience: .gated)
        let opened = try keys.sealText("opened", for: shown)
        // The server lists the approver's own unopened letters, but never a choice still hidden.
        let pending = try keys.sealText("unopened", for: waiting)
        let choice = try keys.sealText("hidden", for: hidden)
        let requester = try pair.replacement.coordinator(pair.owner)
        try await pair.approve(requester, scope: .released, released: [opened, pending])

        await pair.owner.board.loseNextReplacement()
        await #expect(throws: ApprovalBoard.Lost.beforeCommit) { try await requester.resolve() }
        await pair.owner.board.loseNextReply()
        await #expect(throws: ApprovalBoard.Lost.afterCommit) { try await pair.replacement.open(pair.owner) }
        let current = try await pair.confirm(pair.replacement)
        #expect(await pair.owner.board.approvals == 1)
        #expect(current.archiveID != original.archiveID)
        #expect(current.archives[original.archiveID] == nil)
        #expect(try pair.replacement.read("secret." + current.archiveID.encryptionID, synchronized: true) == nil)
        keys.install(try await pair.replacement.session(pair.owner))
        #expect(try keys.openText(opened, for: shown) == "opened")
        #expect(try keys.openText(pending, for: waiting) == "unopened")
        #expect(throws: ContentProtectionError.missingKey) { try keys.openText(choice, for: hidden) }
        #expect(throws: ContentProtectionError.missingKey) { try keys.openText(personal, for: own) }
    }
}

/// One device runs the real Security APIs. A second synthetic service can
/// stand in for an empty Keychain without changing the phone's Apple Account.
private nonisolated struct KeychainPair {
    let first: JourneyStore
    let replacement: JourneyStore
    let peer: JourneyStore
    let owner: ApprovingPhone
    let partner: ApprovingPhone

    init(sharedNamespace: Bool) throws {
        let host = try #require(URL(string: "https://\(UUID().encryptionID).invalid/"))
        let empty = try #require(URL(string: "https://\(UUID().encryptionID).invalid/"))
        let server = RestoreDirectory()
        let board = ApprovalBoard(server: server)
        let alice = UUID(), bob = UUID()
        owner = ApprovingPhone(phone: RestorePhone(user: alice, peer: bob, server: server), board: board)
        partner = ApprovingPhone(phone: RestorePhone(user: bob, peer: alice, server: server), board: board)
        first = try JourneyStore(alice, host, UUID())
        peer = try JourneyStore(bob, host, UUID())
        replacement = try JourneyStore(alice, sharedNamespace ? host : empty, UUID())
    }

    func create() async throws -> EncryptionSession {
        _ = try await first.open(owner, .create)
        _ = try await peer.open(partner, .create)
        return try await confirm(first)
    }

    func confirm(_ active: JourneyStore) async throws -> EncryptionSession {
        guard case .verify(let theirs) = try await peer.open(partner).state.phase,
              case .verify(let mine) = try await active.open(owner).state.phase,
              case .awaitingConfirmation = try await active.open(owner, .verify(code: theirs)).state.phase else {
            throw RestoreError.unexpected
        }
        _ = try await peer.open(partner, .verify(code: mine))
        let session = try await active.session(owner)
        try #require(try await peer.session(partner).identity.epochID == session.identity.epochID)
        return session
    }

    func approve(_ requester: EncryptionCoordinator, scope: RecoveryScope, released: [String] = []) async throws {
        try #require(try replacement.names(synchronized: true).isEmpty)
        let locked = try await requester.resolve()
        try #require(locked.session == nil && locked.state.phase == .recovery(partnerAvailable: true))
        guard case .request(let code, _, let actual) = try await requester.resolve(.request(scope)).state.phase,
              actual == scope else { throw RestoreError.unexpected }
        let (store, remote) = scope == .personal ? (first, owner) : (peer, partner)
        let waiting = try await store.open(remote)
        let request = try #require(waiting.state.requests.first { $0.scope == scope })
        if !released.isEmpty { await remote.board.reopen(request.id, serving: released) }
        _ = try await store.open(remote, .approve(request: request.id, code: code))
    }

    func clean() {
        replacement.clean()
        peer.clean()
        first.clean()
    }
}

/// Capture exactly the synthetic entries inserted by this run. Never clear
/// an access group, a service, or an item whose bytes no longer match.
nonisolated final class JourneyStore: EncryptionStorage, PrivateInvitationRemoving {
    private struct Item: Sendable {
        let name: String
        let synchronized: Bool
        let hash: SHA256.Digest
    }

    private let written = Mutex<[Item]>([])
    private let user: UUID
    private let service: String
    private let installation: UUID
    private let store: EncryptionKeychain
    private let attempts: JourneyStore?
    var typedInvitationAttempts: any EncryptionStorage { attempts ?? self }

    init(_ user: UUID, _ deployment: URL, _ installation: UUID, attempts: JourneyStore? = nil) throws {
        self.attempts = attempts
        self.user = user
        self.installation = installation
        guard deployment.host()?.hasSuffix(".invalid") == true else { throw RestoreError.unexpected }
        service = "no.paeonia.e2ee.v1." + deployment.absoluteString.transcriptHash + "." + user.encryptionID
        store = EncryptionKeychain(user: user, deployment: deployment, installation: installation)
        guard try store.names(synchronized: false).isEmpty, try store.names(synchronized: true).isEmpty else {
            throw RestoreError.unexpected
        }
    }

    func coordinator(_ remote: ApprovingPhone) throws -> EncryptionCoordinator {
        guard remote.phone.user == user else { throw RestoreError.unexpected }
        let vault = EncryptionVault(user: user, storage: self)
        return EncryptionCoordinator(vault: vault, remote: remote, endOtherSignIns: {})
    }

    func open(_ remote: ApprovingPhone, _ action: EncryptionAction = .refresh) async throws -> EncryptionResolution {
        try await coordinator(remote).resolve(action)
    }

    func session(_ remote: ApprovingPhone) async throws -> EncryptionSession {
        let result = try await open(remote)
        guard result.state.phase == .ready, let session = result.session else { throw RestoreError.unexpected }
        return session
    }

    func insert(_ value: Data, name: String, synchronized: Bool) throws {
        guard try read(name, synchronized: synchronized) == nil else { throw RestoreError.unexpected }
        try store.insert(value, name: name, synchronized: synchronized)
        written.withLock { $0.append(Item(name: name, synchronized: synchronized, hash: SHA256.hash(data: value))) }
    }

    func read(_ name: String, synchronized: Bool) throws -> Data? {
        try store.read(name, synchronized: synchronized)
    }

    func names(synchronized: Bool) throws -> [String] {
        try store.names(synchronized: synchronized)
    }

    func removePrivateInvitationItem(named name: String) throws {
        guard EncryptionInvitationStore.isCredential(name) else { throw RestoreError.unexpected }
        guard let data = try read(name, synchronized: false) else { return }
        let digest = SHA256.hash(data: data)
        try written.withLock { records in
            guard let index = records.firstIndex(where: {
                $0.name == name && !$0.synchronized && $0.hash == digest
            }) else { throw RestoreError.unexpected }
            try store.removePrivateInvitationItem(named: name)
            records.remove(at: index)
        }
    }

    func clean() {
        for item in written.withLock({ $0 }) {
            guard let data = try? store.read(item.name, synchronized: item.synchronized),
                  SHA256.hash(data: data) == item.hash else {
                Issue.record("Missing or changed synthetic keychain record")
                continue
            }
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccessGroup as String: "48ZSLD4RMP.no.paeonia.app",
                kSecAttrService as String: item.synchronized ? service : service + "." + installation.encryptionID,
                kSecAttrAccount as String: item.name,
                kSecAttrSynchronizable as String: item.synchronized
            ]
            #expect(SecItemDelete(query as CFDictionary) == errSecSuccess)
        }
    }
}
