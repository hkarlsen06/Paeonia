import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// Exercise the exact action sent when the system confirmation is accepted.
/// The screen was visible before the live directory refresh began.
@MainActor
struct EncryptionSaveDuringRefreshTests {
    @Test(arguments: [false, true])
    func anExplicitSaveWaitsForAnOverlappingRead(fromSettings: Bool) async throws {
        let test = try await Phone()
        defer { test.clean() }
        if fromSettings { test.access.deferCloudRecovery(for: test.device) }
        let screen = EncryptionScreenModel(access: test.access)
        let refresh = try await test.holdRead()
        let release = Task { @MainActor in
            #expect(EncryptionScreenModel(access: test.access).activity == .savingKey)
            #expect((try? test.saved()) == false)
            await test.remote.resume()
        }
        await screen.perform(.enableCloudRecovery(device: test.device))
        await release.value
        await refresh.value
        #expect(screen.keySavedHere(test.device) == true)
        #expect(try test.saved())
        #expect(test.access.state.rotationRecovery == nil)
        #expect(test.access.issue == nil)
        #expect(!test.access.isWorking)
    }

    @Test func losingTheConnectionBeforeSavingDoesNotBlameKeychain() async throws {
        let test = try await Phone()
        defer { test.clean() }
        let screen = EncryptionScreenModel(access: test.access)
        await test.remote.disconnect()
        let issue = await screen.perform(.enableCloudRecovery(device: test.device))
        #expect(issue == .offline)
        #expect(issue?.cloudSaveMessage == .commonOfflineMessage)
        #expect(test.access.needsConnection)
        #expect(test.access.state.cloudRecoveryOffer == test.device)
        #expect(try !test.saved())
        #expect(test.access.issue == nil)
        await test.access.perform(.refresh)
        #expect(try !test.saved())
        await screen.perform(.enableCloudRecovery(device: test.device))
        #expect(try test.saved())
    }

    @Test func leaveBeforeThePreflightCompletesDoesNotSaveAfterSignOut() async throws {
        let test = try await Phone()
        defer { test.clean() }
        let screen = EncryptionScreenModel(access: test.access)
        let started = await test.remote.pauseNext()
        let save = Task { await screen.perform(.enableCloudRecovery(device: test.device)) }
        for await _ in started { break }
        #expect(test.access.activity == .savingKey)
        test.access.close()
        await test.remote.resume()
        _ = await save.value
        #expect(screen.keySavedHere(test.device) == nil)
        #expect(try !test.saved())
    }

    @Test(arguments: [false, true])
    func aSavedKeyNeverOffersLaterEvenWhenTheNextFetchFails(fromSettings: Bool) async throws {
        let test = try await Phone()
        defer { test.clean() }
        if fromSettings { test.access.deferCloudRecovery(for: test.device) }
        let screen = EncryptionScreenModel(access: test.access)
        await test.remote.disconnect(afterReads: 1)
        let issue = await screen.perform(.enableCloudRecovery(device: test.device))
        #expect(issue == nil)
        #expect(try test.saved())
        #expect(screen.keySavedHere(test.device) == true)
        #expect(test.access.state.rotationRecovery == nil)
        screen.deferCloudRecovery(test.device)
        #expect(test.access.state.rotationRecovery == nil)
        #expect(test.vault.deferredCloudRecovery(for: test.device) == fromSettings)
        await test.access.perform(.refresh)
        #expect(test.access.needsConnection)
        #expect(screen.keySavedHere(test.device) == true)
        #expect(test.access.state.rotationRecovery == nil)
    }

    @Test func anInterruptedPinWriteIsAKeychainIssueAndKeepsTheKeyLocal() async throws {
        let test = try await Phone(failPin: true)
        defer { test.clean() }
        let screen = EncryptionScreenModel(access: test.access)
        let issue = await screen.perform(.enableCloudRecovery(device: test.device))
        #expect(issue == .cloudUnavailable)
        #expect(test.access.state.cloudRecoveryOffer == test.device)
        #expect(try !test.saved())
    }

    @Test func settingsExplainsWhenAnotherChangePreventsSaving() async throws {
        let test = try await Phone()
        defer { test.clean() }
        test.access.deferCloudRecovery(for: test.device)
        let screen = EncryptionScreenModel(access: test.access)
        let started = await test.remote.pauseNext()
        let saving = Task { await screen.perform(.enableCloudRecovery(device: test.device)) }
        for await _ in started { break }
        let blocked = await screen.perform(.enableCloudRecovery(device: test.device))
        #expect(blocked == .unavailable)
        #expect(test.access.issue == .unavailable)
        await test.remote.resume()
        _ = await saving.value
        #expect(try test.saved())
    }

    @Test(arguments: [true, false])
    func aBackgroundTransitionWithdrawsConsent(queued: Bool) async throws {
        let test = try await Phone()
        defer { test.clean() }
        let screen = EncryptionScreenModel(access: test.access)
        let synchronized = try test.vault.storage.names(synchronized: true).sorted()
        let refresh = queued ? try await test.holdRead() : nil
        if queued {
            let leave = Task { @MainActor in
                #expect(test.access.savingKey)
                test.access.cancelCloudSave()
                await test.remote.resume()
            }
            await screen.perform(.enableCloudRecovery(device: test.device))
            await leave.value
        } else {
            let started = await test.remote.pauseNext()
            let save = Task { await screen.perform(.enableCloudRecovery(device: test.device)) }
            for await _ in started { break }
            test.access.cancelCloudSave()
            await test.remote.resume()
            #expect(await save.value == .unavailable)
        }
        #expect(!test.access.needsConnection)
        await refresh?.value
        #expect(try test.vault.storage.names(synchronized: true).sorted() == synchronized)
        #expect(try !test.saved())
        #expect(!test.access.savingKey)
        await test.access.perform(.refresh)
        #expect(test.access.state.cloudRecoveryOffer == test.device)
        #expect(try !test.saved())
        await screen.perform(.enableCloudRecovery(device: test.device))
        #expect(try test.saved())
    }

    @Test func aQueuedSavePreservesTheReasonTheDeviceWasLocked() async throws {
        let test = try await Phone()
        defer { test.clean() }
        let refresh = try await test.holdRead()
        let release = Task { @MainActor in
            #expect(test.access.savingKey)
            await test.remote.resume(revoked: true)
        }
        await test.access.perform(.enableCloudRecovery(device: test.device))
        await release.value
        await refresh.value
        #expect(test.access.activeIdentity == nil)
        #expect(test.access.issue == .revoked)
        #expect(!test.access.savingKey)
        #expect(try !test.saved())
    }

    @Test func aLiveRefusalDuringTheSaveKeepsTheRemovalNotice() async throws {
        let test = try await Phone()
        defer { test.clean() }
        let started = await test.remote.pauseNext()
        let save = Task { await test.access.perform(.enableCloudRecovery(device: test.device)) }
        for await _ in started { break }
        #expect(test.access.activity == .savingKey)
        test.access.directoryFailed(PaeoniaConvexError.server(code: "42501", message: "access denied"))
        #expect(test.access.issue == .revoked)
        await test.remote.resume()
        #expect(await save.value == .revoked)
        #expect(test.access.issue == .revoked)
        #expect(test.access.activeIdentity == nil)
        #expect(!test.access.savingKey)
        #expect(try !test.saved())
    }

    @Test func cancellingAfterASignedPinNeverWritesTheKey() async throws {
        let test = try await Phone(cancelAfterPin: true)
        defer { test.clean() }
        let issue = await test.access.perform(.enableCloudRecovery(device: test.device))
        #expect(issue == .unavailable)
        #expect(test.keychain.wrotePin.withLock { $0 })
        #expect(try !test.saved())
        #expect(!test.access.needsConnection)
        #expect(test.access.state.cloudRecoveryOffer == test.device)
    }

    @Test func aQueuedConfirmationExpiresWithoutWaitingForTheNetwork() async throws {
        let test = try await Phone(consentLifetime: .milliseconds(50))
        defer { test.clean() }
        let refresh = try await test.holdRead()
        let issue = await test.access.perform(.enableCloudRecovery(device: test.device))
        #expect(issue == .unavailable)
        #expect(!test.access.savingKey)
        await test.remote.resume()
        await refresh.value
        #expect(try !test.saved())
        #expect(!test.access.isWorking)
        #expect(test.access.state.cloudRecoveryOffer == test.device)
    }

    @Test func anUnreadableSecretAfterInsertionCannotBeDeferredAsLocalOnly() async throws {
        let test = try await Phone(loseReadback: true)
        defer { test.clean() }
        let issue = await test.access.perform(.enableCloudRecovery(device: test.device))
        #expect(issue == .cloudUnconfirmed)
        #expect(test.access.state.cloudSaveUnconfirmed)
        #expect(!test.access.state.cloudRecoveryEnabled)
        #expect(try test.vault.storage.names(synchronized: true).contains("secret." + test.archive.encryptionID))
        await test.remote.disconnect()
        let retry = await test.access.perform(.enableCloudRecovery(device: test.device))
        #expect(retry == .offline)
        #expect(test.access.state.cloudSaveUnconfirmed)
        test.access.deferCloudRecovery(for: test.device)
        #expect(!test.vault.deferredCloudRecovery(for: test.device))
        #expect(test.access.state.rotationRecovery == nil)
        #expect(test.access.state.cloudSaveUnconfirmed)
    }

    @Test(arguments: [true, false])
    func theNextReadSettlesAnUnconfirmedSave(present: Bool) async throws {
        let test = try await Phone(loseReadback: true)
        defer { test.clean() }
        let issue = await test.access.perform(.enableCloudRecovery(device: test.device))
        #expect(issue == .cloudUnconfirmed)
        test.access.deferCloudRecovery(for: test.device)
        #expect(!test.vault.deferredCloudRecovery(for: test.device))
        test.keychain.readback.withLock { $0 = present ? .available : .absent }
        await test.access.perform(.refresh)
        #expect(!test.access.state.cloudSaveUnconfirmed)
        #expect(test.access.state.cloudRecoveryEnabled == present)
        #expect(test.access.state.cloudRecoveryOffer == (present ? nil : test.device))
        #expect(test.access.issue == nil)
    }

    @Test func closingDuringTheReadCancelsTheWaitingSave() async throws {
        let test = try await Phone()
        defer { test.clean() }
        let screen = EncryptionScreenModel(access: test.access)
        let refresh = try await test.holdRead()
        let leave = Task { @MainActor in
            test.access.close()
            await test.remote.resume()
        }
        await screen.perform(.enableCloudRecovery(device: test.device))
        await leave.value
        await refresh.value
        #expect(screen.keySavedHere(test.device) == nil)
        #expect(try !test.saved())
        #expect(!test.access.isWorking)
    }
}

private extension EncryptionSaveDuringRefreshTests {
    @MainActor struct Phone {
        let access: EncryptionAccess
        let remote: SaveDirectory
        let keychain: InterruptingKeychain
        let vault: EncryptionVault
        let archive: UUID
        let device: UUID
        private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

        init(
            failPin: Bool = false, loseReadback: Bool = false, cancelAfterPin: Bool = false,
            consentLifetime: Duration = .seconds(30)
        ) async throws {
            let phone = RestorePhone(user: UUID(), peer: UUID(), server: RestoreDirectory())
            await phone.server.rewind(RestoreSnapshot(couple: nil))
            _ = try await phone.resolve(.create)
            let rotation = try await phone.resolve(.rotate)
            device = try #require(rotation.state.cloudRecoveryOffer)
            archive = try #require(rotation.session?.archiveID)
            keychain = InterruptingKeychain(
                base: phone.storage, failPin: failPin, cancelAfterPin: cancelAfterPin,
                unreadable: loseReadback ? "secret." + archive.encryptionID : nil
            )
            vault = EncryptionVault(user: phone.user, storage: keychain)
            remote = SaveDirectory(phone)
            access = EncryptionAccess(
                encryption: .inMemory(), approvals: OfflineApprovalStore(in: root),
                coordinator: EncryptionCoordinator(vault: vault, remote: remote), consentLifetime: consentLifetime
            )
            await access.open(user: phone.user) { nil }
            try #require(access.state.cloudRecoveryOffer == device)
            try #require(try !saved())
        }

        func holdRead() async throws -> Task<Void, Never> {
            let entered = await remote.pauseNext()
            let task = Task { @MainActor in _ = await access.perform(.refresh) }
            for await _ in entered { break }
            try #require(access.activity == .observing)
            return task
        }

        func saved() throws -> Bool {
            try vault.secret(for: archive, synchronized: true) != nil
        }

        func clean() {
            access.close()
            try? FileManager.default.removeItem(at: root)
        }
    }
}

private actor SaveDirectory: EncryptionRemote {
    private let phone: RestorePhone
    private var held: CheckedContinuation<Void, Never>?
    private var entered: AsyncStream<Void>.Continuation?
    private var disconnectAfter: Int?
    private var revoked = false

    init(_ phone: RestorePhone) { self.phone = phone }

    func pauseNext() -> AsyncStream<Void> {
        let signal = AsyncStream<Void>.makeStream()
        entered = signal.continuation
        return signal.stream
    }

    func resume(revoked: Bool = false) {
        self.revoked = revoked
        held?.resume()
        held = nil
    }

    func disconnect(afterReads: Int = 0) { disconnectAfter = afterReads }

    func directory() async throws -> EncryptionDirectory {
        if let entered {
            self.entered = nil
            await withCheckedContinuation {
                held = $0
                entered.yield()
                entered.finish()
            }
        }
        if Task.isCancelled { throw URLError(.cancelled) }
        if revoked { throw ContentProtectionError.revoked }
        if let remaining = disconnectAfter {
            if remaining == 0 {
                disconnectAfter = nil
                throw URLError(.notConnectedToInternet)
            }
            disconnectAfter = remaining - 1
        }
        return await phone.directory()
    }

    func create(_ creation: VaultCreation) throws { throw RestoreError.unexpected }
    func replace(_ change: VaultReplacement) throws { throw RestoreError.unexpected }
    func request(_ proposal: DeviceProposal) throws -> EncryptionRequest { throw RestoreError.unexpected }
    func fetchRequest(_ id: UUID) throws -> EncryptionRequest { throw RestoreError.unexpected }
    func releasedPage(_ id: UUID, cursor: String?) throws -> ReleasedPage { throw RestoreError.unexpected }
    func storePage(_ upload: HistoryUpload) throws { throw RestoreError.unexpected }
    func historyPage(_ id: UUID, page: Int) throws -> Data { throw RestoreError.unexpected }
    func acceptHistory(_ id: UUID, receipt: String) throws { throw RestoreError.unexpected }
    func decline(_ id: UUID) throws { throw RestoreError.unexpected }
    func approve(_ approval: DeviceApproval) throws { throw RestoreError.unexpected }
    func enroll(_ enrollment: DeviceEnrollment) throws { throw RestoreError.unexpected }
    func propose(_ epoch: RelationshipEpoch) throws { throw RestoreError.unexpected }
    func accept(_ acceptance: EpochAcceptance) throws { throw RestoreError.unexpected }
    func restore(_ receipt: EpochRestoration) throws { throw RestoreError.unexpected }
    func restoreArchives(_ repair: VaultRestoration) throws { throw RestoreError.unexpected }
}

private nonisolated final class InterruptingKeychain: EncryptionStorage {
    enum Readback { case locked, available, absent }
    let readback = Mutex<Readback>(.locked)
    let wrotePin = Mutex(false)
    let cancelAfterPin: Bool
    let base: LifecycleStore
    let failPin: Bool
    let unreadable: String?

    init(base: LifecycleStore, failPin: Bool, cancelAfterPin: Bool, unreadable: String?) {
        self.base = base
        self.failPin = failPin
        self.cancelAfterPin = cancelAfterPin
        self.unreadable = unreadable
    }

    // A device may have all its local pins before any arrive from iCloud.
    private var needsPin: Bool { failPin || (cancelAfterPin && !wrotePin.withLock { $0 }) }

    func read(_ name: String, synchronized: Bool) throws -> Data? {
        if synchronized, needsPin, name.hasPrefix("pin.") { return nil }
        let bytes = try base.read(name, synchronized: synchronized)
        if synchronized, bytes != nil, name == unreadable {
            switch readback.withLock({ $0 }) {
            case .locked: throw ContentProtectionError.locked
            case .absent: return nil
            case .available: break
            }
        }
        return bytes
    }

    func insert(_ value: Data, name: String, synchronized: Bool) throws {
        if synchronized, failPin, name.hasPrefix("pin.") { throw ContentProtectionError.locked }
        try base.insert(value, name: name, synchronized: synchronized)
        if cancelAfterPin, synchronized, name.hasPrefix("pin.") {
            wrotePin.withLock { $0 = true }
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }

    func names(synchronized: Bool) throws -> [String] {
        try base.names(synchronized: synchronized).filter { name in
            if synchronized, name == unreadable, readback.withLock({ $0 == .absent }) { return false }
            return !synchronized || !needsPin || !name.hasPrefix("pin.")
        }
    }
}
