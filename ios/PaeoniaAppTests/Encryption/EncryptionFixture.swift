import CryptoKit
import Foundation
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated enum EncryptionFixture {
    struct Member {
        let id = UUID()
        let archive = UUID()
        let device = UUID()
        let signing = P256.Signing.PrivateKey()
        let key = SymmetricKey(size: .bits256)

        var signer: VerifiedSigner {
            VerifiedSigner(author: id, archive: archive, key: signing.publicKey)
        }
    }

    struct Pair {
        let alice = Member()
        let bob = Member()
        let couple = UUID()
        let epoch = UUID()
        let shared = SymmetricKey(size: .bits256)

        func session(for me: Member) -> EncryptionSession {
            let partner = me.id == alice.id ? bob : alice
            return EncryptionSession(
                identity: EncryptionIdentity(
                    userID: me.id, deviceID: me.device, coupleID: couple, partnerID: partner.id, epochID: epoch
                ),
                archiveID: me.archive, archiveKey: me.key, signingKey: me.signing,
                archives: [me.archive: me.key], epochs: [epoch: shared],
                signers: [me.device: me.signer, partner.device: partner.signer]
            )
        }
    }

    static func makePair() throws -> (alice: PaeoniaEncryption, bob: PaeoniaEncryption) {
        let pair = Pair()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        func encryption(for user: Member) -> PaeoniaEncryption {
            let service = PaeoniaEncryption(
                retries: ContentRetryStore(directory: directory.appending(path: UUID().uuidString))
            )
            service.install(pair.session(for: user))
            return service
        }
        return (encryption(for: pair.alice), encryption(for: pair.bob))
    }

    /// Alice, and Bob on two approved devices that share his archive.
    struct TwoDevices {
        let alice: PaeoniaEncryption
        let bob: PaeoniaEncryption
        let bobOther: PaeoniaEncryption
        let revoke: () -> Void
    }

    static func twoDevices() -> TwoDevices {
        let pair = Pair()
        let other = (device: UUID(), signing: P256.Signing.PrivateKey())
        let otherSigner = VerifiedSigner(author: pair.bob.id, archive: pair.bob.archive, key: other.signing.publicKey)
        func service(_ session: EncryptionSession) -> PaeoniaEncryption {
            let encryption = PaeoniaEncryption.inMemory()
            encryption.install(session)
            return encryption
        }
        func adding(_ session: EncryptionSession, device: UUID? = nil, signing: P256.Signing.PrivateKey? = nil,
                    signers extra: [UUID: VerifiedSigner]) -> EncryptionSession {
            let identity = session.identity
            return EncryptionSession(
                identity: EncryptionIdentity(
                    userID: identity.userID, deviceID: device ?? identity.deviceID, coupleID: identity.coupleID,
                    partnerID: identity.partnerID, epochID: identity.epochID),
                archiveID: session.archiveID, archiveKey: session.archiveKey, signingKey: signing ?? session.signingKey,
                archives: session.archives, epochs: session.epochs,
                signers: session.signers.merging(extra) { $1 })
        }
        let aliceSession = pair.session(for: pair.alice)
        let alice = service(adding(aliceSession, signers: [other.device: otherSigner]))
        let bob = service(adding(pair.session(for: pair.bob), signers: [other.device: otherSigner]))
        let bobOther = service(adding(
            pair.session(for: pair.bob), device: other.device, signing: other.signing,
            signers: [other.device: otherSigner]))
        return TwoDevices(alice: alice, bob: bob, bobOther: bobOther) { alice.install(aliceSession) }
    }
}
