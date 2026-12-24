import Foundation
import Testing
import UIKit
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// The inviter's name and photo travel sealed with a key from the private link.
struct EncryptionInvitePreviewTests {
    let id = UUID()
    let hash = UUID().encryptionID.transcriptHash
    let expiry = Date(timeIntervalSinceNow: 300)

    private func invitation(id: UUID? = nil) throws -> PrivatePairingInvitation {
        try .issue(id: id ?? self.id, code: "0A1C2D", expiresAt: expiry, accountHash: hash)
    }

    private static let photo = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        .jpegData(withCompressionQuality: 0.8) { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }

    @Test func onlyTheLinkOpensTheInvitersNameAndPhoto() throws {
        let inviter = try invitation()
        let card = PairingInviteCard(name: "Robin", photo: Self.photo)
        let sealed = try inviter.sealPreview(card.encoded())
        let joiner = try PrivatePairingInvitation(url: inviter.url)
        #expect(PairingInviteCard.decoded(try joiner.openPreview(sealed)) == card)
        #expect(!sealed.contains("Robin"))
        #expect(try inviter.sealPreview(card.encoded()) != sealed)
        // Another link for the same invite, code and expiry has another secret.
        #expect(throws: (any Error).self) { try invitation().openPreview(sealed) }
        #expect(throws: (any Error).self) { try invitation(id: UUID()).openPreview(sealed) }
    }

    @Test func aChangedTruncatedOrRelabelledPreviewDoesNotOpen() throws {
        let inviter = try invitation()
        let sealed = try inviter.sealPreview(PairingInviteCard(name: "Robin", photo: nil).encoded())
        var flipped = Array(sealed)
        flipped[100] = flipped[100] == "A" ? "B" : "A"
        let altered = [
            String(flipped), String(sealed.dropLast()), String(sealed.dropLast(4)), sealed + "A",
            "pv2." + sealed.dropFirst(4), String(sealed.dropFirst(4)), "pv1.", "pv1.!!!!",
        ]
        for text in altered {
            #expect(throws: (any Error).self) { try inviter.openPreview(text) }
        }
        #expect(throws: (any Error).self) {
            try inviter.openPreview("pv1." + String(repeating: "A", count: PrivatePairingInvitation.previewLimit))
        }
    }

    @Test func everyCardSealsToOneLengthThatTheServerAccepts() throws {
        let inviter = try invitation()
        let cards = [
            PairingInviteCard(name: "R", photo: nil),
            PairingInviteCard(name: nil, photo: Self.photo),
            PairingInviteCard(name: String(repeating: "\u{1}", count: 80), photo: Data(repeating: 0xFF, count: 30_000)),
            PairingInviteCard(name: String(repeating: "👩🏽‍❤️‍👨🏻", count: 64), photo: Data(repeating: 0xFF, count: 30_000)),
        ]
        let lengths = try Set(cards.map { try inviter.sealPreview($0.encoded()).utf8.count })
        #expect(lengths.count == 1)
        #expect(try #require(lengths.first) <= PrivatePairingInvitation.previewLimit)
        #expect(PairingInviteCard(name: nil, photo: Data(count: 30_001)).isEmpty)
        #expect(PairingInviteCard(name: "  ", photo: nil).isEmpty)
    }

    @Test func anOpenedCardKeepsOnlyAShortNameAndARealImage() throws {
        let junkPhoto = try PairingInviteCard(name: " Robin ", photo: Data(repeating: 1, count: 10)).encoded()
        #expect(PairingInviteCard.decoded(junkPhoto) == PairingInviteCard(name: "Robin", photo: nil))
        #expect(PairingInviteCard.decoded(Data(#"{"n":"Robin"}"#.utf8)) == nil)
        let long = Data(#"{"n":"\#(String(repeating: "a", count: 65))"}"#.utf8)
        let padding = Data(repeating: 0x20, count: PairingInviteCard.paddedBytes - long.count)
        #expect(PairingInviteCard.decoded(long + padding) == nil)
    }

    @MainActor @Test func aTypedCodeNeverOpensASealedPreview() {
        let preview = PairingInvitePreview(
            inviteID: id, inviterUserID: UUID(), expiresAt: expiry, hasSafetyWarning: false,
            typedID: UUID(), sealedPreview: "pv1.AAAA"
        )
        #expect(PrivatePairingInvites.openPreview(UUID(), preview: preview, code: "0A1C2D") == nil)
    }
}
