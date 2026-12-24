import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct ContentEncryptionTests {
    @Test func aRetryIsIdenticalButAnEditNeedsANewRevision() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let identity = try alice.requireIdentity()
        let id = identity.userID.uuidString
        let note = ContentBinding("note", object: id, revision: UUID().uuidString)
        let marker = "note-only-\(UUID())"
        let encoded = try alice.sealText(marker, for: note)
        #expect(!encoded.contains(marker))
        #expect(try alice.sealText(marker, for: note) == encoded)
        #expect(try bob.openText(encoded, for: note, author: identity.userID) == marker)
        #expect(throws: (any Error).self) { try alice.sealText(marker + "x", for: note) }
        let edit = ContentBinding("note", object: id, revision: UUID().uuidString)
        #expect(try alice.sealText(marker, for: edit) != encoded)
        #expect(throws: (any Error).self) { try bob.openText(encoded, for: edit) }
    }

    @Test func refusesAnUnapprovedInstallationAndEveryChangedComponent() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let stranger = try EncryptionFixture.makePair().alice
        let binding = ContentBinding("story_caption", object: UUID().uuidString, revision: UUID().uuidString)
        let wire = try alice.sealText("synthetic-photo-caption", for: binding)
        #expect(throws: (any Error).self) { try stranger.openText(wire, for: binding) }
        #expect(throws: (any Error).self) { try bob.openText(wire, for: binding, author: UUID()) }
        #expect(throws: (any Error).self) { try bob.openText("plaintext", for: binding) }
        let parts = wire.components(separatedBy: ".")
        for index in parts.indices {
            var changed = parts
            changed[index] = (changed[index].hasPrefix("A") ? "B" : "A") + changed[index].dropFirst()
            let bad = changed.joined(separator: ".")
            #expect(throws: (any Error).self) { try bob.openText(bad, for: binding) }
        }
    }

    @Test func personalItemsNeverUseThePartnerKey() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let draft = ContentBinding("draft", object: UUID().uuidString, revision: UUID().uuidString, audience: .personal)
        let value = try alice.sealText("private", for: draft)
        #expect(try alice.openText(value, for: draft) == "private")
        #expect(throws: (any Error).self) { try bob.openText(value, for: draft) }
        #expect(throws: (any Error).self) { try bob.openForExport(value, requester: alice.requireIdentity().userID) }
        alice.lock()
        #expect(throws: (any Error).self) { try alice.sealText("private", for: draft) }
        #expect(throws: (any Error).self) { try alice.openText(value, for: draft) }
    }
}

extension ContentEncryptionTests {
    @Test func aRestoredOutboxReusesTheExactWireImageAndRejectsAReplacedDevice() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let store = ContentRetryStore(directory: directory)
        defer { try? store.removeAll() }
        let pair = EncryptionFixture.Pair()
        let keys = pair.session(for: pair.alice)
        let encryption = PaeoniaEncryption(retries: store)
        encryption.install(keys)
        let binding = ContentBinding("note", object: pair.alice.id.encryptionID, revision: UUID().encryptionID)
        let original = try encryption.sealText("same text", for: binding)
        encryption.lock()
        let replacement = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
        replacement.install(keys)
        #expect(try replacement.sealText("same text", for: binding) == original)
        #expect(throws: ContentProtectionError.conflictingRevision) {
            try replacement.sealText("different text", for: binding)
        }
        replacement.install(EncryptionFixture.Pair().session(for: pair.alice))
        #expect(throws: ContentProtectionError.revoked) {
            try replacement.sealText("same text", for: binding)
        }
    }

    @Test func partnerCannotForgeTheAuthorsIdentityWithTheSharedContentKey() throws {
        let pair = EncryptionFixture.Pair()
        let alice = pair.session(for: pair.alice)
        let bob = pair.session(for: pair.bob)
        let binding = ContentBinding("note", object: pair.alice.id.encryptionID, revision: UUID().encryptionID)
        let header = try SealedContentHeader(identity: alice.identity, archive: alice.archiveID, binding: binding)
        let forged = try ContentCipher.seal(Data("forged".utf8), header: header, using: bob)
        #expect(throws: ContentProtectionError.invalidSignature) {
            try ContentCipher(forged).open(using: alice)
        }
    }
}
