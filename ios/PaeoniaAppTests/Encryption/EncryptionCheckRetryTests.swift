import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp

@MainActor
struct EncryptionCheckRetryTests {
    /// A proxy's 502 during the first check left a person who had just signed up on
    /// "Something went wrong" until they tapped Try again (2026-12-19). Pictures that failed meanwhile
    /// wait for the keys too, and stayed away until the app was opened again (2027-01-02).
    @Test(.timeLimit(.minutes(1))) func aGatewayErrorChecksAgainByItselfAndNeverLocksOpenKeys() async throws {
        let pair = try await RestorePair()
        let sessions = try await pair.confirm()
        let couple = try #require(sessions.alice.identity.coupleID)
        let phone = BadGatewayPhone(pair.alice)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let network = NetworkReconnectSignal(paths: { AsyncStream { $0.finish() } })
        var pictures = network.reconnects().makeAsyncIterator()
        let access = EncryptionAccess(
            encryption: .inMemory(), approvals: OfflineApprovalStore(in: root),
            coordinator: EncryptionCoordinator(
                vault: EncryptionVault(user: pair.alice.user, storage: pair.alice.storage), remote: phone
            ),
            retryDelays: [.milliseconds(20)], network: network
        )

        phone.failNextReads(1)
        await access.open(user: pair.alice.user) { nil }
        #expect(access.needsConnection)
        for _ in 0..<200 where !access.canOpen(user: pair.alice.user, couple: couple) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(access.canOpen(user: pair.alice.user, couple: couple))
        #expect(!access.needsConnection)
        #expect(await pictures.next() != nil)

        phone.failNextReads(1)
        await access.perform(.refresh)
        #expect(access.canOpen(user: pair.alice.user, couple: couple))
        #expect(access.needsConnection)
    }

    /// A refusal after a gateway error is the server's answer. It must not keep the retries
    /// going or show the person as offline.
    @Test func aRefusalAfterAGatewayErrorStopsTheRetries() async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        let phone = BadGatewayPhone(pair.alice)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let access = EncryptionAccess(
            encryption: .inMemory(), approvals: OfflineApprovalStore(in: root),
            coordinator: EncryptionCoordinator(
                vault: EncryptionVault(user: pair.alice.user, storage: pair.alice.storage), remote: phone
            ),
            retryDelays: [.milliseconds(20), .milliseconds(20), .milliseconds(20)]
        )

        phone.failNextReads(1)
        phone.refuseAfterFailures()
        await access.open(user: pair.alice.user) { nil }
        #expect(access.needsConnection)
        for _ in 0..<200 where access.needsConnection {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!access.needsConnection)
        let reads = phone.reads
        try await Task.sleep(for: .milliseconds(150))
        #expect(phone.reads == reads)
    }
}

/// Fails directory reads the way a proxy in front of the server does.
private nonisolated final class BadGatewayPhone: EncryptionRemote {
    let phone: RestorePhone
    private let failures = Mutex(0)
    private let refusing = Mutex(false)
    private let readCount = Mutex(0)

    init(_ phone: RestorePhone) {
        self.phone = phone
    }

    var reads: Int { readCount.withLock { $0 } }

    func failNextReads(_ count: Int) { failures.withLock { $0 = count } }

    func refuseAfterFailures() { refusing.withLock { $0 = true } }

    func directory() async throws -> EncryptionDirectory {
        readCount.withLock { $0 += 1 }
        let fails = failures.withLock { left in
            defer { left = max(left - 1, 0) }
            return left > 0
        }
        if fails { throw PaeoniaConvexError.http(status: 502, body: "Bad gateway") }
        if refusing.withLock({ $0 }) { throw PaeoniaConvexError.http(status: 403, body: "Forbidden") }
        return await phone.directory()
    }

    func create(_ creation: VaultCreation) async throws { await phone.create(creation) }
    func replace(_ change: VaultReplacement) async throws { try await phone.replace(change) }
    func request(_ proposal: DeviceProposal) throws -> EncryptionRequest { try phone.request(proposal) }
    func fetchRequest(_ id: UUID) throws -> EncryptionRequest { try phone.fetchRequest(id) }
    func releasedPage(_ id: UUID, cursor: String?) throws -> ReleasedPage {
        try phone.releasedPage(id, cursor: cursor)
    }
    func storePage(_ upload: HistoryUpload) throws { try phone.storePage(upload) }
    func historyPage(_ id: UUID, page: Int) throws -> Data { try phone.historyPage(id, page: page) }
    func acceptHistory(_ id: UUID, receipt: String) throws { try phone.acceptHistory(id, receipt: receipt) }
    func decline(_ id: UUID) throws { try phone.decline(id) }
    func approve(_ approval: DeviceApproval) throws { try phone.approve(approval) }
    func enroll(_ enrollment: DeviceEnrollment) throws { try phone.enroll(enrollment) }
    func propose(_ epoch: RelationshipEpoch) async throws { try await phone.propose(epoch) }
    func accept(_ acceptance: EpochAcceptance) async throws { try await phone.accept(acceptance) }
    func restore(_ receipt: EpochRestoration) async throws { try await phone.restore(receipt) }
    func restoreArchives(_ repair: VaultRestoration) async throws { try await phone.restoreArchives(repair) }
    func resume(_ presence: InstallationPresence) async throws { try await phone.resume(presence) }
}
