import Foundation
import Testing
@testable import PaeoniaApp

struct EncryptionPrivateInvitationTests {
    let id = UUID()
    let hash = UUID().encryptionID.transcriptHash
    let expiry = Date(timeIntervalSinceNow: 300)

    private func invitation() throws -> PrivatePairingInvitation {
        try .issue(id: id, code: "0A1C2D", expiresAt: expiry, accountHash: hash)
    }

    @Test func theInvitationAuthenticatesOnlyTheAccountThatSharedIt() throws {
        let token = try invitation()
        let raw = try token.url
        let read = try PrivatePairingInvitation(url: raw)
        #expect(try read.url == raw)
        #expect(read.id == id)
        #expect(read.code == "0A1C2D")
        #expect(read.matches(accountHash: hash))
        #expect(!read.matches(accountHash: "another".transcriptHash))
        #expect(!raw.absoluteString.contains(hash))
        #expect(try invitation().url != raw)
        #expect(raw.scheme == "paeonia")
        #expect(raw.host() == "connect")
        #expect(raw.query == nil)
        #expect(String(describing: read) == "<private invite>")
        #expect(String(reflecting: read) == "<private invite>")
    }

    @Test func aPendingInvitationCanBeReissuedAfterTheOwnerChangesKeys() throws {
        let storage = LifecycleStore()
        let phone = EncryptionInvitationStore(storage)
        let first = try phone.share(id: id, code: "0A1C2D", expiresAt: expiry, accountHash: hash)
        let second = "next account".transcriptHash
        let next = try phone.share(id: id, code: "0A1C2D", expiresAt: expiry, accountHash: second)
        #expect(try first.url != next.url)
        #expect(!first.matches(accountHash: second))
        #expect(!next.matches(accountHash: hash))
        #expect(next.matches(accountHash: second))
        let repeatShare = try phone.share(id: id, code: "0A1C2D", expiresAt: expiry, accountHash: second)
        #expect(try repeatShare.url == next.url)
    }

    @Test func truncationAlternateEncodingsExpiryAndOtherRoutesCannotImportASecret() throws {
        let token = try invitation()
        let raw = try token.url.absoluteString
        let altered = [
            raw.replacingOccurrences(of: "paeonia://connect", with: "https://paeonia.no/join"),
            raw.replacingOccurrences(of: "paeonia://connect", with: "paeonia://join"),
            raw.replacingOccurrences(of: "connect/", with: "connect:443/"),
            raw.replacingOccurrences(of: "connect/", with: "user@connect/"),
            raw.replacingOccurrences(of: "1C2D", with: "1C2%44"),
            raw.replacingOccurrences(of: "#", with: "?test=yes#"),
            raw.replacingOccurrences(of: "pi1.", with: "pi2."),
            String(raw.dropLast()), raw + "=", raw + "A"
        ]
        for text in altered {
            let url = try #require(URL(string: text))
            #expect(throws: ContentProtectionError.self) { try PrivatePairingInvitation(url: url) }
        }
        #expect(throws: ContentProtectionError.expired) {
            try PrivatePairingInvitation(url: token.url, now: expiry)
        }
        let replaced = try #require(URL(string: raw.replacingOccurrences(of: "0A1C2D#", with: "0A1C2E#")))
        let alteredCode = try PrivatePairingInvitation(url: replaced)
        #expect(!alteredCode.matches(accountHash: hash))
    }
}
