import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct PairingInvitationQRTests {
    @Test func scanningPreservesTheSameCredentialAsSharingTheWholeMessage() throws {
        let hash = UUID().encryptionID.transcriptHash
        let original = try PrivatePairingInvitation.issue(
            id: UUID(), code: "01ABCD", expiresAt: .now.addingTimeInterval(600), accountHash: hash
        )
        let url = try original.url
        let shared = PairingInviteActionCluster.message(.pairingInviteShareMessage, url: url)
        let inbox = EncryptionInvitationStore(LifecycleStore())
        let scanned = PendingJoinInvite.scanned(url.absoluteString) {
            try inbox.capture(PrivatePairingInvitation(url: $0))
        }
        let pending = try #require(scanned)
        let reference = try #require(pending.reference)
        let received = try inbox.incoming(reference)
        let sharedLink = PairingInviteCode.joinLink(in: shared)
        let sameLink = try received.url == sharedLink
        #expect(sameLink)
        #expect(pending.code == original.code)
        #expect(received.matches(accountHash: hash))
    }

    @Test func scanningRejectsPublicAndDamagedInvitationsEvenWhenTheVisibleCodeIsValid() throws {
        let code = "01ABCD"
        let url = try PrivatePairingInvitation.issue(
            id: UUID(), code: code, expiresAt: .now.addingTimeInterval(600),
            accountHash: UUID().encryptionID.transcriptHash
        ).url
        let text = url.absoluteString
        for candidate in [
            code, try PairingJoinURL.make(inviteCode: code).absoluteString,
            try PairingJoinURL.makeAppURL(inviteCode: code).absoluteString,
            "paeonia://connect/" + code, String(text.dropLast()), text + "\u{0}",
            text.replacingOccurrences(of: "paeonia://", with: "other://"),
            PairingInviteActionCluster.message(.pairingInviteShareMessage, url: url)
        ] {
            let invite = PendingJoinInvite.scanned(candidate) { _ in UUID() }
            #expect(invite == nil)
        }

        let missing = PendingJoinInvite.scanned(text) { _ in nil }
        let locked = PendingJoinInvite.scanned(text) { _ in throw ContentProtectionError.locked }
        #expect(missing == nil && locked == nil)
    }
}
