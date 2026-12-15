import Foundation
import Testing
@testable import PaeoniaApp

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

    @Test func aLostReadbackCannotClaimThatTheKeyWasDelivered() async throws {
        let test = try await Phone()
        defer { test.clean() }
        let screen = EncryptionScreenModel(access: test.access)
        await test.remote.disconnect(afterReads: 1)
        let issue = await screen.perform(.enableCloudRecovery(device: test.device))
        #expect(issue == .offline)
        #expect(try test.saved())
        #expect(screen.keySavedHere(test.device) == false)
        #expect(test.access.state.cloudRecoveryOffer == test.device)
        await test.access.perform(.refresh)
        #expect(screen.keySavedHere(test.device) == true)
        #expect(test.access.state.cloudRecoveryOffer == nil)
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

    @MainActor private struct Phone {
        let access: EncryptionAccess
        let remote: SaveDirectory
        let vault: EncryptionVault
        let archive: UUID
        let device: UUID
        private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

        init() async throws {
            let phone = RestorePhone(user: UUID(), peer: UUID(), server: RestoreDirectory())
            await phone.server.rewind(RestoreSnapshot(couple: nil))
            _ = try await phone.resolve(.create)
            let rotation = try await phone.resolve(.rotate)
            device = try #require(rotation.state.cloudRecoveryOffer)
            archive = try #require(rotation.session?.archiveID)
            vault = EncryptionVault(user: phone.user, storage: phone.storage)
            remote = SaveDirectory(phone)
            access = EncryptionAccess(
                encryption: .inMemory(), approvals: OfflineApprovalStore(in: root),
                coordinator: EncryptionCoordinator(vault: vault, remote: remote)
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

    init(_ phone: RestorePhone) { self.phone = phone }

    func pauseNext() -> AsyncStream<Void> {
        let signal = AsyncStream<Void>.makeStream()
        entered = signal.continuation
        return signal.stream
    }

    func resume() {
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
