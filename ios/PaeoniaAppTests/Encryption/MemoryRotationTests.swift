import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct MemoryRotationTests {
    typealias Row = MemoryProtection.Row

    /// The add and every tick seal the title for the item id. Each operation owns its own retry
    /// bytes, so an earlier operation's ciphertext neither blocks nor stands in for a later one.
    @Test func aFreshTickAfterRotationSealsAgainWhileEarlierOperationsKeepTheirReceiptCheck() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().encryptionID)
        let service = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
        defer { try? service.purge() }
        let pair = EncryptionFixture.Pair()
        let old = pair.session(for: pair.alice)
        let next = Self.rotated(pair, previous: old)
        let item = UUID().encryptionID
        func operation(_ path: String) -> (String, Row) {
            var args: Row = ["p_item_id": item, "p_client_operation_id": UUID().encryptionID, "p_title": " Swim "]
            if path.hasSuffix("done") { args["p_done"] = true }
            return (path, args)
        }
        func seal(_ operation: (String, Row)) throws -> String {
            var args = operation.1
            try MemoryProtection.protect(path: operation.0, arguments: &args, encryption: service)
            return try #require(args["p_title"] as? String)
        }
        let binding = ContentBinding("together_item", object: item, revision: item)
        service.install(old)
        let add = operation("visits:save_together_item")
        let queuedTick = operation("visits:set_together_item_done")
        let added = try seal(add)
        let queued = try seal(queuedTick)
        #expect(try seal(add) == added && seal(queuedTick) == queued)

        service.install(next)
        let tick = operation("visits:set_together_item_done")
        let ticked = try seal(tick)
        #expect(try service.inspect(ticked).epoch == next.identity.epochID)
        #expect(try service.inspect(ticked).binding == binding)
        #expect(try service.openText(ticked, for: binding, author: pair.alice.id) == "Swim")
        #expect(try seal(tick) == ticked)

        Self.expectReceiptCheck(for: [add, queuedTick], after: next, from: pair.epoch, seal: seal)
        let reissued = try PaeoniaEncryption.$pendingIdentity.withValue(next.identity) {
            try PaeoniaEncryption.$retryEpoch.withValue(pair.epoch) { try seal(add) }
        }
        #expect(reissued != added && reissued != ticked)
        #expect(try service.inspect(reissued).epoch == next.identity.epochID)
        #expect(try seal(tick) == ticked)
    }

    /// Each earlier operation still needs its receipt checked, and only for its own key period.
    static func expectReceiptCheck(
        for operations: [(String, Row)], after next: EncryptionSession, from epoch: UUID,
        seal: ((String, Row)) throws -> String
    ) {
        for earlier in operations {
            #expect(throws: ContentProtectionError.revoked) { try seal(earlier) }
            PaeoniaEncryption.$pendingIdentity.withValue(next.identity) {
                #expect(throws: RotationRequired(previousEpoch: epoch)) { try seal(earlier) }
                PaeoniaEncryption.$retryEpoch.withValue(UUID()) {
                    #expect(throws: ContentProtectionError.revoked) { try seal(earlier) }
                }
            }
        }
    }

    static func rotated(_ pair: EncryptionFixture.Pair, previous: EncryptionSession) -> EncryptionSession {
        let device = UUID(), epoch = UUID(), archive = UUID()
        let signing = P256.Signing.PrivateKey()
        let secret = SymmetricKey(size: .bits256)
        var archives = previous.archives
        archives[archive] = secret
        var epochs = previous.epochs
        epochs[epoch] = SymmetricKey(size: .bits256)
        var signers = previous.signers
        signers[device] = VerifiedSigner(author: pair.alice.id, archive: archive, key: signing.publicKey)
        return EncryptionSession(
            identity: EncryptionIdentity(
                userID: pair.alice.id, deviceID: device, coupleID: pair.couple, partnerID: pair.bob.id, epochID: epoch
            ),
            archiveID: archive, archiveKey: secret, signingKey: signing,
            archives: archives, epochs: epochs, signers: signers
        )
    }
}
