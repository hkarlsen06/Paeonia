import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

extension LocalPrivacyPurgeTests {
    @Test func anInterruptedOldLedgerStillClearsTheFormerOwnersPrivateData() async throws {
        let owner = UUID()
        let suite = "LegacyPurge.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ledger = #"[{"ownerUserID":"\#(owner)","scope":{"departingUser":{}}}]"#
        defaults.set(Data(ledger.utf8), forKey: "privacy.pendingRecordPurges.v1")
        let store = try PaeoniaLocalStore(inMemory: true)
        try seedAllRecords(ownerUserID: owner, in: ModelContext(store.container))
        let index = FakeSpotlightIndex(indexed: ["private photo"])
        let files = RetryFiles()
        let retryStore = UserDefaultsLocalPrivacyPurgeRetryStore(defaults: try #require(UserDefaults(suiteName: suite)))
        let purger = LocalPrivacyPurgeService(
            recordStore: SwiftDataLocalPrivacyRecordStore(container: store.container),
            privateContentPurger: files, entityIndex: index, retryStore: retryStore, automaticallyRetry: false
        )
        #expect(await purger.retryPendingPurges() == .completed)
        #expect(try counts(ownerUserID: owner, container: store.container) == .empty)
        #expect(await index.indexed.isEmpty)
        #expect(await files.remaining.isEmpty)
    }

    @Test func aLockedInvitationRetriesForOnlyTheDepartingOwner() async throws {
        let owner = UUID()
        let ledger = InMemoryLocalPrivacyPurgeRetryStore()
        let store = try PaeoniaLocalStore(inMemory: true)
        let files = RetryFiles(lockOnce: true)
        let purger = LocalPrivacyPurgeService(
            recordStore: SwiftDataLocalPrivacyRecordStore(container: store.container),
            privateContentPurger: files, entityIndex: FakeSpotlightIndex(indexed: []),
            retryStore: ledger, automaticallyRetry: false
        )
        #expect(await purger.purge(ownerUserID: owner, scope: .relationshipAccessHidden) == .completed)
        #expect(await files.invitationOwners.isEmpty)
        #expect(await purger.purge(ownerUserID: owner, scope: .departingUser) == .recordsPendingRetry)
        let pending = try #require(await ledger.request(for: owner))
        #expect(pending.pending == [.files(.invitations): .departingUser])
        #expect(await purger.retryPendingPurges() == .completed)
        #expect(await files.invitationOwners == [owner, owner])
        #expect(await files.remaining.isEmpty)
    }

    @Test func anOlderCompletionCannotRemoveAnIdenticalNewRequest() async throws {
        let owner = UUID()
        let suite = "ConcurrentPurge.\(UUID())"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let defaults = try #require(UserDefaults(suiteName: suite))
        let ledger = UserDefaultsLocalPrivacyPurgeRetryStore(defaults: defaults)
        let request = LocalPrivacyPurgeRequest(ownerUserID: owner, scope: .departingUser)
        try await ledger.enqueue(request)
        let previous = try await ledger.enqueue(request)
        let latest = try await ledger.enqueue(request)
        try await ledger.replace(previous, with: nil)
        #expect(try await ledger.request(for: owner) == latest)
    }

    @Test func staleSpotlightRemovalDoesNotBroadenALaterTemporaryHide() async throws {
        let owner = UUID()
        let store = try PaeoniaLocalStore(inMemory: true)
        let index = FakeSpotlightIndex(indexed: ["former partner"], failuresBeforeSuccess: 1)
        let purger = LocalPrivacyPurgeService(
            recordStore: SwiftDataLocalPrivacyRecordStore(container: store.container),
            privateContentPurger: RetryFiles(), entityIndex: index,
            retryStore: InMemoryLocalPrivacyPurgeRetryStore(), automaticallyRetry: false
        )
        try #require(await purger.purge(ownerUserID: owner, scope: .departingUser) == .recordsPendingRetry)
        try seedAllRecords(ownerUserID: owner, in: ModelContext(store.container))
        #expect(await purger.purge(ownerUserID: owner, scope: .relationshipAccessHidden) == .completed)
        #expect(await index.indexed.isEmpty)
        #expect(try counts(ownerUserID: owner, container: store.container) == .afterHide)
    }
}

private actor RetryFiles: LocalPrivateContentPurging {
    private(set) var remaining = Set(LocalPrivateFileGroup.allCases)
    private(set) var invitationOwners: [UUID] = []
    private let lockOnce: Bool

    init(lockOnce: Bool = false) { self.lockOnce = lockOnce }

    func purge(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) {}

    func removePrivateFiles(_ group: LocalPrivateFileGroup, ownerUserID: UUID, scope: LocalPrivacyPurgeScope) throws {
        if group == .invitations {
            invitationOwners.append(ownerUserID)
            if lockOnce, invitationOwners.count == 1 { throw ContentProtectionError.locked }
        }
        remaining.remove(group)
    }
}
