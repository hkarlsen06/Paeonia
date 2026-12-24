import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// A verified pair like `EncryptionFixture.makePair()`, with the sessions kept so a test
/// can unlock a reader again or give it fewer keys.
nonisolated struct LiveFeedKeys {
    let pair = EncryptionFixture.Pair()
    let alice: PaeoniaEncryption
    let bob: PaeoniaEncryption

    init() {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        func encryption() -> PaeoniaEncryption {
            PaeoniaEncryption(retries: ContentRetryStore(directory: directory.appending(path: UUID().uuidString)))
        }
        alice = encryption()
        bob = encryption()
        alice.install(pair.session(for: pair.alice))
        bob.install(pair.session(for: pair.bob))
    }

    func unlockAlice() {
        alice.install(pair.session(for: pair.alice))
    }

    /// Alice on a phone that has the couple's newer relationship key but not the one Bob
    /// sealed with. Bob's content reports a missing key there. Alice's own content still opens.
    func aliceWithoutTheEarlierKey() -> PaeoniaEncryption {
        let current = pair.session(for: pair.alice)
        let me = current.identity
        let newer = UUID()
        let reader = PaeoniaEncryption.inMemory()
        reader.install(EncryptionSession(
            identity: EncryptionIdentity(
                userID: me.userID, deviceID: me.deviceID, coupleID: me.coupleID, partnerID: me.partnerID, epochID: newer
            ),
            archiveID: current.archiveID, archiveKey: current.archiveKey, signingKey: current.signingKey,
            archives: current.archives, epochs: [newer: SymmetricKey(size: .bits256)], signers: current.signers
        ))
        return reader
    }
}

/// What a server could change in a sealed daily page whose answer details are the reader's
/// own answer followed by the partner's. Each one must be refused before it reaches the cache.
nonisolated enum DailyAnswerTamper: String, CaseIterable, Sendable {
    /// The partner's text, labelled with a revision it was not sealed under.
    case otherRevision
    /// The reader's own sealed text, presented as the partner's answer.
    case otherAuthorsText
    /// The partner's answer, labelled as the reader's own.
    case partnerMarkedAsOwn
    /// The partner's answer, moved to the reader as author and role.
    case partnerAnswerMovedToReader
    /// An author who is not a member of the couple.
    case strangerAuthor
    /// The server claiming the partner's answer can't be read here, which only this phone may decide.
    case serverMarkedUnreadable
    /// The partner's answer revealed before the reader answered.
    case revealedBeforeOwnAnswer
    /// A withheld partner answer that still carries its sealed text.
    case hiddenAnswerKeepsText

    func apply(to wire: Data) throws -> Data {
        typealias Row = [String: Any]
        var pages = try #require(JSONSerialization.jsonObject(with: wire) as? [Row])
        let details = try #require(pages.first?["answer_details"] as? [Row])
        try #require(details.count == 2)
        let own = details[0]
        var partner = details[1]
        try #require(own["is_own_answer"] as? Bool == true && partner["is_own_answer"] as? Bool == false)
        switch self {
        case .otherRevision: partner["answer_revision"] = UUID().uuidString
        case .otherAuthorsText: partner["text_body"] = own["text_body"]
        case .partnerMarkedAsOwn: partner["is_own_answer"] = true
        case .partnerAnswerMovedToReader:
            partner["answer_user_id"] = own["answer_user_id"]
            partner["is_own_answer"] = true
        case .strangerAuthor: partner["answer_user_id"] = UUID().uuidString
        case .serverMarkedUnreadable: partner["unreadable"] = true
        case .revealedBeforeOwnAnswer: break
        case .hiddenAnswerKeepsText: partner["can_view_answer"] = false
        }
        pages[0]["answer_details"] = self == .revealedBeforeOwnAnswer ? [partner] : [own, partner]
        return try JSONSerialization.data(withJSONObject: pages)
    }
}
