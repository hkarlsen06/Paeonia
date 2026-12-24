import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct EncryptionLifecycleTests {
    @Test func aPinnedDeviceRepublishesTheSameSignedVaultAfterARestore() async throws {
        let vault = EncryptionVault(user: UUID(), storage: LifecycleStore())
        let remote = LifecycleDirectory(user: vault.user)
        let original = try await EncryptionCoordinator(vault: vault, remote: remote).resolve(.create)
        await remote.restoreEmptySnapshot()
        let restarted = EncryptionCoordinator(vault: vault, remote: remote)
        let recovered = try await restarted.resolve()
        #expect(recovered.state.phase == .ready)
        #expect(recovered.session?.identity == original.session?.identity)
        #expect(recovered.session?.archiveKey == original.session?.archiveKey)
        let attempts = await remote.attempts
        #expect(attempts.count == 2)
        #expect(attempts.first?.account == attempts.last?.account)
        #expect(attempts.first?.proof == attempts.last?.proof)
    }

    @Test func firstSetupResumesSameSignedOperationAfterRestart() async throws {
        let vault = EncryptionVault(user: UUID(), storage: LifecycleStore())
        let remote = LifecycleDirectory(user: vault.user, interrupted: .beforeCommit)
        let initial = EncryptionCoordinator(vault: vault, remote: remote)
        await #expect(throws: LifecycleDirectory.Interrupted.self) { try await initial.resolve(.create) }
        let restarted = EncryptionCoordinator(vault: vault, remote: remote)
        #expect(try await restarted.resolve().state.phase == .setup)
        let session = try await restarted.resolve(.create)
        #expect(session.state.phase == .ready)
        #expect(session.state.cloudRecoveryEnabled)
        let attempts = await remote.attempts
        #expect(attempts.count == 2)
        #expect(attempts.first?.proof == attempts.last?.proof)
        #expect(attempts.first?.account == attempts.last?.account)
        #expect(session.session?.identity.deviceID == attempts.first?.device.id)
    }

    @Test func interruptedReplyRetainsOriginalCloudRecoveryIntent() async throws {
        let vault = EncryptionVault(user: UUID(), storage: LifecycleStore())
        let remote = LifecycleDirectory(user: vault.user, interrupted: .afterCommit)
        let initial = EncryptionCoordinator(vault: vault, remote: remote)
        await #expect(throws: LifecycleDirectory.Interrupted.self) { try await initial.resolve(.create) }
        let resumed = try await EncryptionCoordinator(vault: vault, remote: remote).resolve()
        #expect(resumed.state.phase == .ready)
        #expect(resumed.state.cloudRecoveryEnabled)
        #expect(await remote.attempts.count == 1)
        let archive = try #require(resumed.session?.archiveID)
        #expect(try vault.secret(for: archive, synchronized: true) != nil)
    }

    @Test func missingServerVaultCannotReplaceALocalOrSyncedIdentity() async throws {
        for sync in [true, false] {
            let vault = EncryptionVault(user: UUID(), storage: LifecycleStore())
            try vault.save(SymmetricKey(size: .bits256), for: UUID(), synchronized: sync)
            let remote = LifecycleDirectory(user: vault.user)
            let client = EncryptionCoordinator(vault: vault, remote: remote)
            await #expect(throws: ContentProtectionError.revoked) { try await client.resolve() }
            await #expect(throws: ContentProtectionError.revoked) { try await client.resolve(.create) }
            #expect(await remote.attempts.isEmpty)
        }
    }

    @Test func freshLoginCannotReadOrSilentlyReplaceAnExistingArchive() async throws {
        let user = UUID()
        let remote = LifecycleDirectory(user: user)
        let enrolled = EncryptionCoordinator(vault: .init(user: user, storage: LifecycleStore()), remote: remote)
        _ = try await enrolled.resolve(.create)
        let login = EncryptionCoordinator(vault: .init(user: user, storage: LifecycleStore()), remote: remote)
        let locked = try await login.resolve()
        #expect(locked.state.phase == .recovery(partnerAvailable: false))
        #expect(locked.session == nil)
        await #expect(throws: ContentProtectionError.revoked) { try await login.resolve(.create) }
        #expect(await remote.attempts.count == 1)
    }
}

nonisolated final class LifecycleStore: EncryptionStorage, PrivateInvitationRemoving {
    private let values = Mutex<[Bool: [String: Data]]>([:])
    private let installation: LifecycleStore?

    init(installation: LifecycleStore? = nil) { self.installation = installation }
    var typedInvitationAttempts: any EncryptionStorage { installation ?? self }

    func insert(_ value: Data, name: String, synchronized: Bool) throws {
        values.withLock { $0[synchronized, default: [:]][name] = value }
    }

    func read(_ name: String, synchronized: Bool) throws -> Data? {
        values.withLock { $0[synchronized]?[name] }
    }

    func removePrivateInvitationItem(named name: String) throws {
        guard EncryptionInvitationStore.isCredential(name) else { throw ContentProtectionError.wrongContext }
        values.withLock { $0[false]?[name] = nil }
    }

    func names(synchronized: Bool) throws -> [String] {
        values.withLock { Array($0[synchronized, default: [:]].keys) }
    }
}

actor LifecycleDirectory: EncryptionRemote {
    func restoreEmptySnapshot() { committed = nil }
    enum Interrupted: Error {
        case beforeCommit, afterCommit, unexpected
    }

    let user: UUID
    private(set) var attempts: [VaultCreation] = []
    private var committed: VaultCreation?
    private let interrupted: Interrupted?

    init(user: UUID, interrupted: Interrupted? = nil) {
        self.user = user
        self.interrupted = interrupted
    }

    func directory() throws -> EncryptionDirectory {
        let owner = EncryptionPerson(
            userID: user, accounts: committed.map { [$0.account] } ?? [], devices: committed.map { [$0.device] } ?? []
        )
        return EncryptionDirectory(account: owner, partner: nil, coupleID: nil, epochs: [], requests: [])
    }

    func create(_ creation: VaultCreation) throws {
        attempts.append(creation)
        if attempts.count == 1, interrupted == .beforeCommit { throw Interrupted.beforeCommit }
        committed = creation
        if attempts.count == 1, interrupted == .afterCommit { throw Interrupted.afterCommit }
    }

    func replace(_ change: VaultReplacement) throws { throw Interrupted.unexpected }
    func request(_ proposal: DeviceProposal) throws -> EncryptionRequest { throw Interrupted.unexpected }
    func fetchRequest(_ id: UUID) throws -> EncryptionRequest { throw Interrupted.unexpected }
    private var pages = [ReleasedPage]()
    private(set) var uploads = [HistoryUpload]()
    private var replacements = [Int: Data]()

    func serve(_ sources: [ReleasedPage]) {
        pages = sources
    }

    func substitute(_ page: Int, with packet: Data) {
        replacements[page] = packet
    }

    func releasedPage(_ id: UUID, cursor: String?) throws -> ReleasedPage {
        guard !pages.isEmpty else { throw Interrupted.unexpected }
        return pages.removeFirst()
    }

    func storePage(_ upload: HistoryUpload) throws {
        guard upload.page == uploads.count else { throw Interrupted.unexpected }
        uploads.append(upload)
    }

    func historyPage(_ id: UUID, page: Int) throws -> Data {
        guard uploads.indices.contains(page), uploads[page].grantID == id else { throw Interrupted.unexpected }
        return replacements[page] ?? uploads[page].packet
    }
    func acceptHistory(_ id: UUID, receipt: String) throws { throw Interrupted.unexpected }
    func decline(_ id: UUID) throws { throw Interrupted.unexpected }
    func approve(_ approval: DeviceApproval) throws { throw Interrupted.unexpected }
    func enroll(_ enrollment: DeviceEnrollment) throws { throw Interrupted.unexpected }
    func propose(_ epoch: RelationshipEpoch) throws { throw Interrupted.unexpected }
    func accept(_ acceptance: EpochAcceptance) throws { throw Interrupted.unexpected }
    func restore(_ receipt: EpochRestoration) throws { throw Interrupted.unexpected }
    func restoreArchives(_ repair: VaultRestoration) throws { throw Interrupted.unexpected }
}
