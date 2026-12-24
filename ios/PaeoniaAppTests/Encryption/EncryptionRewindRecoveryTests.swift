import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct EncryptionRewindRecoveryTests {
    @Test func aLostRotationReplyStillProtectsTheCloudPinWhenTheOwnerReturns() async throws {
        let pair = try await RestorePair()
        let old = try await pair.confirm()
        let snapshot = await pair.server.state
        var interrupted = pair.alice
        interrupted.losesReplacementReply = true
        await #expect(throws: URLError.self) { try await interrupted.resolve(.rotate) }

        let verified = try await pair.alice.resolve()
        let next = try #require(verified.session)
        #expect(next.archiveID != old.alice.archiveID)
        #expect(!verified.state.cloudRecoveryEnabled)
        let tablet = try copiedCloud(from: pair.alice)
        let vault = EncryptionVault(user: tablet.user, storage: tablet.storage)
        #expect(try vault.secret(for: next.archiveID, synchronized: true) == nil)
        #expect(try vault.installation(for: next.archiveID) == nil)
        let newest = try #require(try vault.pins().max { $0.generation < $1.generation })
        try #require(newest.generation == 2)
        await pair.server.rewind(snapshot)
        let result = try await tablet.resolve()
        guard case .missingRepairKey = result.state.phase else { throw RestoreError.unexpected }
        #expect(result.session == nil)
        #expect(await pair.server.attempts.isEmpty)
    }

    @Test func theCloudPinIncludesSignedRepairRecordsButNeverTheRemovedDevicesNewKey() async throws {
        let pair = try await RestorePair()
        let old = try await pair.confirm()
        let snapshot = await pair.server.state
        let next = try #require(try await pair.alice.resolve(.rotate).session)
        let tablet = try copiedCloud(from: pair.alice)
        let vault = EncryptionVault(user: tablet.user, storage: tablet.storage)
        await pair.server.rewind(snapshot)
        let owner = await tablet.directory().account
        let pins = try vault.pins()
        let head = try #require(pins.max { $0.generation < $1.generation })
        try #require(head.generation == 2)
        #expect(try vault.secret(for: old.alice.archiveID, synchronized: true) != nil)
        #expect(try vault.secret(for: next.archiveID, synchronized: true) == nil)
        #expect(try vault.installation(for: next.archiveID) == nil)
        let suffix = try vault.missingReceipts(after: owner, to: head, pins: pins)
        #expect(suffix.map(\.account.archiveID) == [next.archiveID])
        #expect(await pair.server.attempts.isEmpty)
    }

    @Test func aKeylessTabletCanRetireTheWholeLostBranchOnlyAfterAnExplicitChoice() async throws {
        let pair = try await RestorePair()
        let old = try await pair.confirm()
        let snapshot = await pair.server.state
        let current = try #require(try await pair.alice.resolve(.rotate).session)
        let tablet = try copiedCloud(from: pair.alice)
        await pair.server.rewind(snapshot)
        let gated = try await tablet.resolve()
        guard case .missingRepairKey(let offer) = gated.state.phase else { throw RestoreError.unexpected }
        #expect(gated.session == nil)
        let stale = EncryptionAccessState.Repair(previous: "-", latest: offer.latest)
        await #expect(throws: ContentProtectionError.staleRevision) {
            try await tablet.resolve(.replaceDuringRepair(stale))
        }
        #expect(try await tablet.resolve(.startOver).state.phase == gated.state.phase)
        #expect(await pair.server.attempts.isEmpty)
        let result = try await tablet.resolve(.replaceDuringRepair(offer))
        guard case .verify = result.state.phase else { throw RestoreError.unexpected }
        let new = try #require(result.session)
        #expect(new.identity.epochID == nil)
        #expect(new.archives.count == 1)
        #expect(new.archives[old.alice.archiveID] == nil)
        #expect(new.archives[current.archiveID] == nil)
        let owner = await tablet.directory().account
        #expect(owner.accounts.count == 3)
        #expect(owner.accounts[1].archiveID == current.archiveID)
        #expect(owner.devices.filter { $0.revokedAt == nil }.map(\.id) == [new.identity.deviceID])
        #expect(await pair.server.attempts == [.restoreArchives])
        await #expect(throws: ContentProtectionError.staleRevision) {
            try await tablet.resolve(.replaceDuringRepair(offer))
        }
    }

    @Test func aLateSecretStopsReplacementAndRepairsTheOriginalBranch() async throws {
        let pair = try await RestorePair()
        let before = await pair.server.state
        let next = try #require(try await pair.alice.resolve(.rotate).session)
        let tablet = try copiedCloud(from: pair.alice)
        await pair.server.rewind(before)
        guard case .missingRepairKey(let offer) = try await tablet.resolve().state.phase else {
            throw RestoreError.unexpected
        }
        let source = EncryptionVault(user: pair.alice.user, storage: pair.alice.storage)
        let destination = EncryptionVault(user: tablet.user, storage: tablet.storage)
        let secret = try #require(try source.secret(for: next.archiveID, synchronized: false))
        try destination.save(secret, for: next.archiveID, synchronized: true)
        await #expect(throws: ContentProtectionError.staleRevision) {
            try await tablet.resolve(.replaceDuringRepair(offer))
        }
        #expect(await pair.server.attempts.isEmpty)
        _ = try await pair.alice.resolve()
        #expect(try await tablet.directory().account.current()?.archiveID == next.archiveID)
        #expect(await pair.server.attempts == [.replace])
    }

    private func copiedCloud(from source: RestorePhone) throws -> RestorePhone {
        let tablet = RestorePhone(user: source.user, peer: source.peer, server: source.server)
        for name in try source.storage.names(synchronized: true) {
            let data = try #require(try source.storage.read(name, synchronized: true))
            try tablet.storage.insert(data, name: name, synchronized: true)
        }
        return tablet
    }
}
