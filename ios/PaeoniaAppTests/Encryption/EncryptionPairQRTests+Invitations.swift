import CoreImage
import Foundation
import SwiftUI
import Testing
@testable import PaeoniaApp

extension EncryptionPairQRTests {
    @Test func anInvitationSurvivesPixelsButCannotBecomeAKeyCheck() throws {
        let invitation = try exampleInvite()
        let code = try #require(EncryptionPairQR(invitation: invitation))
        let symbol = try decode(#require(code.image()))
        let (reader, writer) = try comparisons()
        guard case let .code(value) = EncryptionPairQR.readInvitation(symbol) else {
            Issue.record("Camera did not see an invitation.")
            return
        }
        let matches = value == invitation
        #expect(matches)
        #expect(symbol.message?.contains("://") == false)
        #expect(EncryptionPairQR.read(symbol, comparison: reader) == .invalid)
        let comparison = try scan(payload: writer.makeQR())
        #expect(EncryptionPairQR.readInvitation(comparison) == .invalid)
        #expect(EncryptionPairQR.readInvitation(try scan("0123456789ABCDEF0123456789ABCDEF")) == .invalid)
    }

    @Test func anInvitationNeedsTheEntireCanonicalPrivateLink() throws {
        let invitation = try exampleInvite()
        let qr = try #require(EncryptionPairQR(invitation: invitation))
        let symbol = try decode(#require(qr.image()))
        let text = try #require(symbol.message)
        let other = try #require(EncryptionPairQR(invitation: exampleInvite()))
        let changed = try decode(#require(other.image()))
        for altered in [text + "\0", String(text.dropLast()), text + " ", invitation] {
            let mismatch = EncryptionPairQR.Symbol(message: altered, descriptor: symbol.descriptor)
            #expect(EncryptionPairQR.readInvitation(mismatch) == .invalid)
        }
        for descriptor in [nil, changed.descriptor] {
            let mismatch = EncryptionPairQR.Symbol(message: text, descriptor: descriptor)
            #expect(EncryptionPairQR.readInvitation(mismatch) == .invalid)
        }
        let publicCode = String(invitation.prefix { $0 != "#" })
        for bad in [publicCode, invitation + " ", publicCode + "#", "https://example.org/"] {
            #expect(EncryptionPairQR(invitation: bad) == nil)
        }
    }

    @MainActor @Test func allowingTheCameraContinuesTheInvitationInTheSameAttempt() async throws {
        let camera = Camera()
        var scans = 0
        let session = EncryptionPairQRSession(camera: camera) { _ in scans += 1 }
        camera.permission = {
            session.sceneChanged(to: .inactive)
            return true
        }
        session.sceneChanged(to: .active)
        await session.requestCamera()
        #expect(!session.isPreparing)
        session.sceneChanged(to: .active)
        #expect(session.isPreparing)
        session.start()
        let qr = try #require(EncryptionPairQR(invitation: exampleInvite()))
        let symbol = try decode(#require(qr.image()))
        let callback = try #require(camera.frame)
        callback(symbol)
        callback(symbol)
        #expect(camera.authorizations == 1)
        #expect(scans == 1)
        #expect(!camera.running)
        #expect(session.isClosed)
    }

    private func exampleInvite() throws -> String {
        try PrivatePairingInvitation.issue(
            id: UUID(), code: "AB2345", expiresAt: .now.addingTimeInterval(500),
            accountHash: String(repeating: "a", count: 64)
        ).url.absoluteString
    }
}
