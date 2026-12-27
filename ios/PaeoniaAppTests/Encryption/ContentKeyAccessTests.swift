import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct ContentKeyAccessTests {
    @Test func aNewHistoryApprovalInvalidatesInFlightReadsEvenOnTheSameDevice() throws {
        let pair = EncryptionFixture.Pair()
        var keys = pair.session(for: pair.alice)
        let service = PaeoniaEncryption.inMemory()
        let first = UUID()
        let second = UUID()
        keys.updateHistoryRevision(grants: [first, second])
        let initial = try #require(keys.historyRevision)
        service.install(keys)
        let active = service.accessGeneration

        keys.updateHistoryRevision(grants: [second, first])
        #expect(keys.historyRevision == initial)
        service.install(keys)
        #expect(service.accessGeneration == active)

        keys.updateHistoryRevision(grants: [first, UUID()])
        #expect(keys.historyRevision != initial)
        service.install(keys)
        #expect(service.accessGeneration != active)
        #expect(try service.requireIdentity() == keys.identity)

        let approved = keys.historyRevision
        keys.released[UUID()] = SymmetricKey(size: .bits256)
        keys.updateHistoryRevision(grants: [first, second])
        #expect(keys.historyRevision != approved)
        #expect(keys.historyRevision != initial)
    }

    @Test func offlineHistoryCannotWriteSignOrExportUntilTheDirectoryIsCurrent() throws {
        let pair = EncryptionFixture.Pair()
        let keys = pair.session(for: pair.alice)
        let service = PaeoniaEncryption.inMemory()
        service.install(keys)
        let first = service.accessGeneration
        let text = try service.sealText("a saved note", for: message)
        service.installOffline(keys)
        #expect(service.isOffline)
        #expect(service.accessGeneration != first)
        let reading = service.accessGeneration
        #expect(try service.requireIdentity() == keys.identity)
        #expect(try service.openText(text, for: message) == "a saved note")
        #expect(throws: ContentProtectionError.locked) { try service.requireOnlineIdentity() }
        #expect(throws: ContentProtectionError.locked) { try service.sealText("later", for: message) }
        #expect(throws: ContentProtectionError.locked) { try service.sealEphemeral(Data(), for: gated) }
        #expect(throws: ContentProtectionError.locked) { try service.authenticationCode(Data(), domain: "game") }
        #expect(throws: ContentProtectionError.locked) { try service.openForExport(text, requester: pair.alice.id) }
        service.install(keys)
        #expect(service.accessGeneration != reading)
        #expect(!service.isOffline)
        #expect(try service.requireOnlineIdentity() == keys.identity)
        let active = service.accessGeneration
        service.install(keys)
        #expect(active == service.accessGeneration)
        service.lock()
        #expect(!service.isOffline)
        #expect(throws: ContentProtectionError.locked) { try service.requireIdentity() }
    }

    @Test func aWaitForTheCheckEndsWithEveryOutcome() async throws {
        let pair = EncryptionFixture.Pair()
        let keys = pair.session(for: pair.alice)
        let outcomes: [@Sendable (PaeoniaEncryption) -> Void] = [
            { $0.install(keys) }, { $0.stopConfirming() }, { $0.lock() }
        ]
        for outcome in outcomes {
            let service = PaeoniaEncryption.inMemory()
            await service.waitUntilConfirmed()
            service.installOffline(keys, confirming: true)
            #expect(throws: ContentProtectionError.locked) { try service.sealText("later", for: message) }
            let waiting = Task { await service.waitUntilConfirmed() }
            let cancelled = Task { await service.waitUntilConfirmed() }
            cancelled.cancel()
            await cancelled.value
            #expect(service.isConfirming)
            outcome(service)
            await waiting.value
            #expect(!service.isConfirming)
        }
    }

    @Test func aRejectedCheckCannotAuthorizeWorkEvenIfAnotherAccountIsReady() async throws {
        let pair = EncryptionFixture.Pair()
        let service = PaeoniaEncryption.inMemory()
        service.installOffline(pair.session(for: pair.alice), confirming: true)
        let check = try #require(service.pendingConfirmation)
        service.lock()
        service.install(pair.session(for: pair.bob))
        await #expect(throws: ContentProtectionError.revoked) {
            try await service.confirmedGeneration(for: check)
        }
    }

    private let message = ContentBinding("thread_body", object: UUID().encryptionID, revision: UUID().encryptionID)
    private let draft = ContentBinding(
        "draft", object: UUID().encryptionID, revision: UUID().encryptionID, audience: .personal
    )
    private let gated = ContentBinding(
        "letter_body", object: UUID().encryptionID, revision: UUID().encryptionID, audience: .gated
    )

    @Test func retainedAuthorHistoryUsesNoDeliveryKeysAfterSeparation() throws {
        let pair = EncryptionFixture.Pair()
        let original = pair.session(for: pair.alice)
        let service = PaeoniaEncryption()
        service.install(original)
        let body = Data("a synthetic author".utf8)
        let delivered = try service.sealEphemeral(body, for: message)
        let detached = EncryptionSession(
            identity: .init(userID: pair.alice.id, deviceID: UUID(), coupleID: nil, partnerID: nil, epochID: nil),
            archiveID: original.archiveID, archiveKey: original.archiveKey, signingKey: original.signingKey,
            archives: original.archives, epochs: [:], signers: original.signers
        )
        service.install(detached)
        #expect(throws: ContentProtectionError.wrongContext) {
            try service.open(delivered, for: message, author: pair.alice.id)
        }
        #expect(try service.openForExport(delivered, requester: pair.alice.id) == body)
        #expect(throws: ContentProtectionError.wrongContext) {
            try service.openForExport(delivered, requester: pair.bob.id)
        }
    }

    @Test func approvedSharedHistoryCanBeExportedWithoutRecoveringTheOriginalArchive() throws {
        let pair = EncryptionFixture.Pair()
        let original = pair.session(for: pair.alice)
        let service = PaeoniaEncryption()
        service.install(original)
        let body = Data("a synthetic message".utf8)
        let delivered = try service.sealEphemeral(body, for: message)
        let notReleased = try service.sealEphemeral(body, for: gated)
        let personal = try service.sealEphemeral(body, for: draft)
        let identity = EncryptionIdentity(
            userID: pair.alice.id, deviceID: UUID(), coupleID: pair.couple, partnerID: pair.bob.id, epochID: UUID()
        )
        let restored = try EncryptionSession(
            identity: identity, archiveID: UUID(), archiveKey: .init(size: .bits256), signingKey: .init(),
            archives: [:], epochs: [:], signers: original.signers,
            released: [pair.epoch: original.sharedKey(for: pair.epoch)]
        )
        service.install(restored)
        #expect(try service.open(delivered, for: message, author: pair.alice.id) == body)
        #expect(throws: ContentProtectionError.missingKey) {
            try service.open(personal, for: draft, author: pair.alice.id)
        }
        service.install(pair.session(for: pair.bob))
        #expect(throws: ContentProtectionError.wrongContext) {
            try service.open(personal, for: draft)
        }
        service.install(restored)
        #expect(try service.openForExport(delivered, requester: pair.alice.id) == body)
        for value in [notReleased, personal] {
            #expect(throws: (any Error).self) { try service.openForExport(value, requester: pair.alice.id) }
        }
    }

    @Test func pendingWorkCannotStartUsingTheIncomingAccount() throws {
        let pair = EncryptionFixture.Pair()
        let service = PaeoniaEncryption()
        service.install(pair.session(for: pair.alice))
        let earlier = try service.requireIdentity()
        try PaeoniaEncryption.$pendingIdentity.withValue(earlier) {
            let current = try service.requireIdentity()
            #expect(current == earlier)
            service.install(pair.session(for: pair.bob))
            #expect(throws: ContentProtectionError.revoked) { try service.requireIdentity() }
            #expect(throws: ContentProtectionError.revoked) { try service.sealEphemeral(Data(), for: message) }
        }
        #expect(try service.requireIdentity().userID == pair.bob.id)
    }
}
