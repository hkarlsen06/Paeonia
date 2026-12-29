#if os(iOS)
import Foundation
import Observation
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// The app opens on what this phone saved while the server still checks the device.
@MainActor
extension OfflineEncryptionTests {
    @Test func aSlowServerNeverHoldsSavedContentAndCallsWaitForItsAnswer() async throws {
        let saved = try await Saved()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OfflineApprovalStore(in: root)
        try await store.save(saved.approved, checkedAt: saved.when, ifCurrent: store.generation)
        let keys = PaeoniaEncryption.inMemory()
        let (asked, asking) = AsyncStream<Void>.makeStream()
        let (answer, answering) = AsyncStream<Void>.makeStream()
        let requests = Mutex(0)
        let client = PaeoniaConvexClient(
            deploymentURL: try #require(URL(string: "https://offline.invalid")), encryption: keys
        ) {
            requests.withLock { $0 += 1 }
            asking.yield()
            for await _ in answer { break }
            throw URLError(.timedOut)
        }
        let access = EncryptionAccess(
            encryption: keys, approvals: store,
            coordinator: EncryptionCoordinator(vault: saved.vault, remote: EncryptionGateway(client: client))
        )
        let opening = Task { await access.open(user: saved.member.owner) { saved.member } }
        for await _ in asked { break }
        #expect(access.canReadOffline(saved.member))
        #expect(!access.canOpen(user: saved.member.owner, couple: saved.member.couple))
        #expect(!access.needsConnection)
        #expect(throws: ContentProtectionError.locked) { try keys.requireOnlineIdentity() }

        let letters = Task { try await client.query("letters:get_letters") as [String] }
        for _ in 0..<20 { await Task.yield() }
        #expect(requests.withLock { $0 } == 1)

        answering.finish()
        await opening.value
        #expect(access.canReadOffline(saved.member))
        #expect(access.needsConnection)
        #expect(!keys.isConfirming)
        // It failed without a connection, and never asked the server under unapproved keys.
        await #expect(throws: ContentProtectionError.locked) { try await letters.value }
        #expect(requests.withLock { $0 } == 1)
    }

    @Test func approvalKeepsReadsThatStartedWithTheSavedContent() async throws {
        let saved = try await Saved()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OfflineApprovalStore(in: root)
        try await store.save(saved.approved, checkedAt: saved.when, ifCurrent: store.generation)
        let keys = PaeoniaEncryption.inMemory()
        let access = EncryptionAccess(
            encryption: keys, approvals: store,
            coordinator: EncryptionCoordinator(vault: saved.vault, remote: saved.pair.alice)
        )
        let member = saved.member
        var reading: UInt64?
        await access.open(user: member.owner, prepareHistory: { _, _ in
            #expect(access.canReadOffline(member))
            #expect(keys.isConfirming)
            reading = keys.accessGeneration
        }) { member }
        #expect(access.canOpen(user: member.owner, couple: member.couple))
        #expect(!keys.isConfirming)
        #expect(keys.accessGeneration == reading)
    }

    /// The tabs are on the screen all the time, so nothing but the keys makes them look for a waiting share again.
    @Test func aWaitingShareIsLookedForAgainWhenTheServerConfirmsTheKeys() async throws {
        let saved = try await Saved()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OfflineApprovalStore(in: root)
        try await store.save(saved.approved, checkedAt: saved.when, ifCurrent: store.generation)
        let access = EncryptionAccess(
            encryption: .inMemory(), approvals: store,
            coordinator: EncryptionCoordinator(vault: saved.vault, remote: saved.pair.alice)
        )
        let member = saved.member
        let account = CameraSender.Account(userID: member.owner, coupleID: member.couple)
        var opened: ShareInbox.Chance?
        let looksAgain = Mutex(false)
        await access.open(user: member.owner, prepareHistory: { _, _ in
            opened = withObservationTracking {
                ShareInbox.Chance(account: account, isActive: true, access: access)
            } onChange: {
                looksAgain.withLock { $0 = true }
            }
        }) { member }
        #expect(opened != nil)
        #expect(looksAgain.withLock { $0 })
        #expect(opened != ShareInbox.Chance(account: account, isActive: true, access: access))
    }

    @Test func aRemovedPhoneLocksWhenTheServerAnswersAndForgetsWhatItSaved() async throws {
        let saved = try await Saved()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OfflineApprovalStore(in: root)
        try await store.save(saved.approved, checkedAt: saved.when, ifCurrent: store.generation)
        let replacement = RestorePhone(user: saved.member.owner, peer: saved.member.partner, server: saved.pair.server)
        _ = try await replacement.resolve(.startOver)
        let keys = PaeoniaEncryption.inMemory()
        let access = EncryptionAccess(
            encryption: keys, approvals: store,
            coordinator: EncryptionCoordinator(vault: saved.vault, remote: saved.pair.alice)
        )
        await access.open(user: saved.member.owner) { saved.member }
        #expect(access.activeIdentity == nil)
        #expect(!keys.isConfirming)
        #expect(throws: ContentProtectionError.locked) { try keys.requireIdentity() }
        let restart = try disconnected(saved, store: OfflineApprovalStore(in: root))
        await restart.open(user: saved.member.owner) { saved.member }
        #expect(restart.activeIdentity == nil)
    }
}
#endif
