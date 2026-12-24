import CryptoKit
import Foundation

/// The only messages a partner can send to the check screen. Opening the
/// matching page cannot stand in for a scan, a comparison or a confirmation.
package nonisolated enum PartnerCheckChoice: UInt8, CaseIterable, Sendable {
    case scan = 1, show, listen, read

    var complement: Self {
        switch self {
        case .scan: .show
        case .show: .scan
        case .listen: .read
        case .read: .listen
        }
    }
}

/// A passive observer need not know which method the couple chose. At this
/// point the directory may still be lying about the other account. Never
/// use this channel for content, camera activation, or evidence of identity.
package nonisolated struct PartnerCheckChannel: Equatable, Sendable {
    package typealias Scope = EncryptionAccessState.VerificationScope
    package let verification: Scope
    package let scope: String

    package init(scope: Scope, proposal: String?, settings: Bool) {
        verification = scope
        let context = scope.scanContext(showingHere: scope.scansByDefault, proposal: proposal)
        self.scope = ("guide1." + (settings ? "repeat." : "pair.") + context).transcriptHash
    }

    package struct Key: Sendable {
        package let scope: Scope
        fileprivate let secret: SymmetricKey

        package init(pair: VerifiedPair, archive: PersonalArchive) throws {
            guard pair.own.transcript == archive.account.transcript else { throw ContentProtectionError.wrongContext }
            scope = Scope(pair)
            let context = scope.scanContext(showingHere: scope.scansByDefault, proposal: nil)
            let agreement = try archive.agreement.sharedSecretFromKeyAgreement(with: pair.peer.agreement)
            secret = agreement.hkdfDerivedSymmetricKey(
                using: SHA256.self, salt: Data(context.utf8),
                sharedInfo: Data("no.paeonia.check-navigation.1".utf8), outputByteCount: 32
            )
        }
    }

    package struct State: Codable, Sendable {
        package let choice: Choice?

        package init(choice: Choice?) {
            self.choice = choice
        }
    }

    package struct Choice: Codable, Sendable {
        @EncryptionID package var id: UUID
        @EncryptionID package var deviceID: UUID
        package let sealed: Data

        package init(id: UUID, deviceID: UUID, sealed: Data) {
            _id = EncryptionID(wrappedValue: id)
            _deviceID = EncryptionID(wrappedValue: deviceID)
            self.sealed = sealed
        }

        enum CodingKeys: String, CodingKey { case id, deviceID = "device_id", sealed }
    }

    package struct Command: Encodable, Sendable {
        @EncryptionID package var coupleID: UUID
        package let scope: String
        @EncryptionID package var id: UUID
        @EncryptionID package var deviceID: UUID
        package let sealed: Data?
        package var signature: Data

        enum CodingKeys: String, CodingKey {
            case coupleID = "couple_id", scope, id, deviceID = "device_id", sealed, signature
        }

        package var choice: Choice? { sealed.map { Choice(id: id, deviceID: deviceID, sealed: $0) } }

        package var transcript: String {
            ["partner-check1", coupleID.encryptionID, scope, id.encryptionID, deviceID.encryptionID,
             sealed?.base64EncodedString() ?? "-"].joined(separator: ".")
        }
    }

    package func command(
        for method: PartnerCheckChoice, session: EncryptionSession, now: Date = .now
    ) throws -> Command {
        var bytes = UUID().uuid
        let seconds = UInt32(clamping: Int(now.timeIntervalSince1970)).bigEndian
        withUnsafeMutableBytes(of: &bytes) { $0.storeBytes(of: seconds, as: UInt32.self) }
        let id = UUID(uuid: bytes)
        let context = associatedData(id, device: session.identity.deviceID, sending: true)
        let box = try AES.GCM.seal(Data([method.rawValue]), using: key(session), authenticating: context)
        guard let sealed = box.combined else { throw ContentProtectionError.malformed }
        return try signed(session, id, sealed)
    }

    package func dismiss(_ id: UUID, session: EncryptionSession) throws -> Command {
        _ = try key(session)
        return try signed(session, id, nil)
    }

    package func received(_ packet: Choice, session: EncryptionSession, now: Date = .now) throws -> PartnerCheckChoice {
        let issued = withUnsafeBytes(of: packet.id.uuid) { $0.loadUnaligned(as: UInt32.self).bigEndian }
        // The service keeps a choice for ten minutes. Allow for delivery and clock skew.
        guard (-120...630).contains(now.timeIntervalSince1970 - Double(issued)), packet.sealed.count == 29,
              session.identity.deviceID != packet.deviceID else { throw ContentProtectionError.unverified }
        let context = associatedData(packet.id, device: packet.deviceID, sending: false)
        let box = try AES.GCM.SealedBox(combined: packet.sealed)
        let data = try AES.GCM.open(box, using: key(session), authenticating: context)
        guard let byte = data.first, let method = PartnerCheckChoice(rawValue: byte) else {
            throw ContentProtectionError.malformed
        }
        return method.complement
    }

    private func key(_ session: EncryptionSession) throws -> SymmetricKey {
        guard let key = session.partnerGuide, key.scope == verification else {
            throw ContentProtectionError.wrongContext
        }
        return key.secret
    }

    private func associatedData(_ id: UUID, device: UUID, sending: Bool) -> Data {
        let direction = verification.scansByDefault == sending ? "a" : "b"
        return Data([scope, direction, id.encryptionID, device.encryptionID].joined(separator: ".").utf8)
    }

    private func signed(_ session: EncryptionSession, _ id: UUID, _ packet: Data?) throws -> Command {
        var write = Command(
            coupleID: verification.couple, scope: scope, id: id, deviceID: session.identity.deviceID,
            sealed: packet, signature: Data()
        )
        write.signature = try write.transcript.signed(by: session.signingKey)
        return write
    }
}
