import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct ContentRotationTests {
    @Test func mixedPrivateAndSharedRetriesRequireTheSameRelationshipReceipt() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().encryptionID)
        let service = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
        defer { try? service.purge() }
        let pair = EncryptionFixture.Pair()
        let original = pair.session(for: pair.alice)
        let next = rotated(pair, previous: original)
        let history = ContentBinding("draw_guess_history", object: "game", revision: "turn", audience: .personal)
        let seed = ContentBinding("piccante_seed", object: "game", revision: "hide", audience: .personal)
        service.install(original)
        let oldHistory = try service.sealText("prior words", for: history)
        let oldSeed = try service.sealText("piccante_seed", for: seed)
        service.install(next)
        #expect(throws: ContentProtectionError.revoked) { try service.sealText("prior words", for: history) }
        try PaeoniaEncryption.$pendingIdentity.withValue(next.identity) {
            let required = RotationRequired(previousEpoch: pair.epoch)
            #expect(throws: required) { try service.sealText("prior words", for: history) }
            #expect(throws: required) { try service.sealText("piccante_seed", for: seed) }
            PaeoniaEncryption.$retryEpoch.withValue(UUID()) {
                #expect(throws: ContentProtectionError.revoked) { try service.sealText("prior words", for: history) }
            }
            let changed = try reissue("prior words", using: service, binding: history, previous: pair.epoch)
            #expect(oldHistory != changed)
            #expect(try service.openText(changed, for: history) == "prior words")
            #expect(try service.inspect(changed).archive == next.archiveID)
            let unchanged = try reissue("piccante_seed", using: service, binding: seed, previous: pair.epoch)
            #expect(unchanged == oldSeed)
            // A lost reply on the second attempt still uses the same salts.
            #expect(try service.sealText("piccante_seed", for: seed) == oldSeed)
            let third = rotated(pair, previous: next)
            service.install(third)
            let previousEpoch = try #require(next.identity.epochID)
            try PaeoniaEncryption.$pendingIdentity.withValue(third.identity) {
                #expect(throws: RotationRequired(previousEpoch: previousEpoch)) {
                    try service.sealText("piccante_seed", for: seed)
                }
                let last = try reissue("piccante_seed", using: service, binding: seed, previous: previousEpoch)
                #expect(last == oldSeed)
            }
        }
    }

    @Test func aLateSuccessOnlyRetiresTheExactRetryFilesItUsed() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().encryptionID)
        let service = PaeoniaEncryption(retries: ContentRetryStore(directory: folder))
        defer { try? service.purge() }
        let pair = EncryptionFixture.Pair()
        service.install(pair.session(for: pair.alice))
        let note = ContentBinding("couple_note", object: "note", revision: "first")
        let pin = ContentBinding("location_fix", object: "fix", revision: "first")
        let next = ContentBinding("location_fix", object: "fix", revision: "next")
        let sent = ContentRetryBatch()
        let waiting = ContentRetryBatch()
        let sentNote = try service.sealText("walk", for: note)
        try ContentRetryBatch.$current.withValue(sent) {
            #expect(try service.sealText("walk", for: note) == sentNote)
            _ = try service.sealText("old pin", for: pin)
        }
        let newer = try ContentRetryBatch.$current.withValue(waiting) { try service.sealText("new pin", for: next) }
        let owner = folder.appending(path: pair.alice.id.encryptionID)
        #expect(try FileManager.default.contentsOfDirectory(atPath: owner.path).count == 2)
        sent.finish()
        sent.finish()
        #expect(try FileManager.default.contentsOfDirectory(atPath: owner.path).count == 1)
        #expect(try service.sealText("new pin", for: next) == newer)
        waiting.finish()
        #expect(try FileManager.default.contentsOfDirectory(atPath: owner.path).isEmpty)
    }

    @Test func onlyAScopedRotationMayChangeTheRetryImagesKey() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().encryptionID)
        let service = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
        defer { try? service.purge() }
        let pair = EncryptionFixture.Pair()
        let old = pair.session(for: pair.alice)
        let next = rotated(pair, previous: old)
        let binding = ContentBinding("note", object: pair.alice.id.encryptionID, revision: UUID().encryptionID)
        let text = "synthetic original"
        service.install(old)
        let first = try service.sealText(text, for: binding)
        service.install(next)
        #expect(throws: ContentProtectionError.revoked) { try service.sealText(text, for: binding) }
        try PaeoniaEncryption.$pendingIdentity.withValue(next.identity) {
            #expect(throws: RotationRequired(previousEpoch: pair.epoch)) { try service.sealText(text, for: binding) }
            #expect(throws: ContentProtectionError.conflictingRevision) {
                try service.sealText(text + "changed", for: binding)
            }
            PaeoniaEncryption.$retryEpoch.withValue(UUID()) {
                #expect(throws: ContentProtectionError.revoked) { try service.sealText(text, for: binding) }
            }
            let after = try reissue(text, using: service, binding: binding, previous: pair.epoch)
            #expect(first != after)
            #expect(try service.inspect(after).epoch == next.identity.epochID)
            #expect(try service.openText(after, for: binding) == text)
            #expect(try service.sealText(text, for: binding) == after)
            #expect(throws: (any Error).self) { try ContentCipher(after).open(using: old) }
        }
    }

    private func reissue(
        _ text: String, using service: PaeoniaEncryption, binding: ContentBinding, previous: UUID
    ) throws -> String {
        try PaeoniaEncryption.$retryEpoch.withValue(previous) {
            try service.sealText(text, for: binding)
        }
    }

    @Test func changingTheCoupleCannotReaddressAnOldMessage() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().encryptionID)
        let service = PaeoniaEncryption(retries: ContentRetryStore(directory: folder))
        defer { try? service.purge() }
        let pair = EncryptionFixture.Pair()
        service.install(pair.session(for: pair.alice))
        let binding = ContentBinding("chat", object: UUID().encryptionID, revision: UUID().encryptionID)
        let value = try service.sealText("original", for: binding)
        let next = EncryptionFixture.Pair().session(for: pair.alice)
        service.install(next)
        PaeoniaEncryption.$pendingIdentity.withValue(next.identity) {
            PaeoniaEncryption.$retryEpoch.withValue(pair.epoch) {
                #expect(throws: ContentProtectionError.revoked) { try service.sealText("original", for: binding) }
            }
        }
        service.install(pair.session(for: pair.alice))
        #expect(try service.sealText("original", for: binding) == value)
    }

    private func rotated(_ pair: EncryptionFixture.Pair, previous: EncryptionSession) -> EncryptionSession {
        let device = UUID()
        let epoch = UUID()
        let signing = P256.Signing.PrivateKey()
        let archive = UUID()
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

extension ContentRotationTests {
    @Test(arguments: [false, true])
    func aDifferentInstallationCannotReissueAPersonalOrSamePeriodWrite(personal: Bool) throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().encryptionID)
        let service = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
        defer { try? service.purge() }
        let pair = EncryptionFixture.Pair()
        let old = pair.session(for: pair.alice)
        let binding = ContentBinding(
            personal ? "profile_name" : "note", object: pair.alice.id.encryptionID,
            revision: UUID().encryptionID, audience: personal ? .personal : .shared
        )
        service.install(old)
        let saved = try service.sealText("original", for: binding)
        let replacement = personal ? rotated(pair, previous: old) : enrolled(pair, alongside: old)
        service.install(replacement)
        #expect(throws: ContentProtectionError.revoked) { try service.sealText("original", for: binding) }
        PaeoniaEncryption.$pendingIdentity.withValue(replacement.identity) {
            #expect(throws: DeliveryUnconfirmed.self) { try service.sealText("original", for: binding) }
        }
        service.install(old)
        #expect(try service.sealText("original", for: binding) == saved)
    }

    private func enrolled(_ pair: EncryptionFixture.Pair, alongside old: EncryptionSession) -> EncryptionSession {
        let device = UUID()
        let signing = P256.Signing.PrivateKey()
        var signers = old.signers
        signers[device] = VerifiedSigner(author: pair.alice.id, archive: old.archiveID, key: signing.publicKey)
        return EncryptionSession(
            identity: EncryptionIdentity(
                userID: pair.alice.id, deviceID: device, coupleID: pair.couple, partnerID: pair.bob.id,
                epochID: pair.epoch
            ),
            archiveID: old.archiveID, archiveKey: old.archiveKey, signingKey: signing,
            archives: old.archives, epochs: old.epochs, signers: signers
        )
    }
}

extension ContentRotationTests {
    @Test func discardingOneUnconfirmedChangeKeepsEveryOtherWritesRetryBytes() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().encryptionID)
        let service = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
        defer { try? service.purge() }
        let pair = EncryptionFixture.Pair()
        let alice = pair.session(for: pair.alice)
        let bob = pair.session(for: pair.bob)
        let id = UUID()
        let keep = UUID()
        let first = ContentBinding("note", object: pair.alice.id.encryptionID, revision: id.encryptionID)
        let next = ContentBinding("note", object: pair.alice.id.encryptionID, revision: keep.encryptionID)
        let other = ContentBinding("note", object: pair.bob.id.encryptionID, revision: id.encryptionID)
        func attempt(_ operation: UUID, _ binding: ContentBinding) throws -> String {
            try ContentRetryBatch.$current.withValue(ContentRetryBatch(operation: operation)) {
                try service.sealText("writing", for: binding)
            }
        }
        service.install(bob)
        let untouched = try attempt(id, other)
        service.install(alice)
        _ = try attempt(id, first)
        let pending = try attempt(keep, next)
        #expect(throws: ContentProtectionError.revoked) { try service.forgetStopped(id, for: bob.identity) }
        try service.forgetStopped(id, for: alice.identity)
        try service.forgetStopped(id, for: alice.identity)
        let owner = directory.appending(path: pair.alice.id.encryptionID)
        let files = try FileManager.default.contentsOfDirectory(atPath: owner.path)
        #expect(files.count == 1)
        #expect(try attempt(keep, next) == pending)
        service.install(bob)
        #expect(try attempt(id, other) == untouched)
    }
}
