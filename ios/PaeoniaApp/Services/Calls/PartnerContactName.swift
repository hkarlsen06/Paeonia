import CryptoKit
import Foundation

/// The app only needs to know if the person changed a name it wrote to Contacts.
/// The phone keeps the comparison key outside defaults and all extension groups.
nonisolated struct PartnerContactName: Codable, Equatable, Sendable {
    let owner: UUID
    private let tag: Data

    static func keychain(for owner: UUID) -> WidgetProjectionKeychain {
        WidgetProjectionKeychain(
            service: "no.paeonia.calls.contact-name.v1", account: owner.uuidString, group: "48ZSLD4RMP.no.paeonia.app"
        )
    }

    init(_ name: String, owner: UUID, partner: UUID, contactID: String, key: SymmetricKey) {
        self.owner = owner
        tag = Data(HMAC<SHA256>.authenticationCode(
            for: Self.input(name, owner: owner, partner: partner, contactID: contactID), using: key
        ))
    }

    func matches(_ name: String, partner: UUID, contactID: String) -> Bool {
        guard let key = try? Self.keychain(for: owner).read() else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(
            tag, authenticating: Self.input(name, owner: owner, partner: partner, contactID: contactID), using: key
        )
    }

    private static func input(_ name: String, owner: UUID, partner: UUID, contactID: String) -> Data {
        let prefix = "\(owner.uuidString):\(partner.uuidString):\(contactID.utf8.count):\(contactID)"
        return Data((prefix + name.precomposedStringWithCanonicalMapping).utf8)
    }
}

nonisolated extension PartnerContact.Record {
    func matchesName(_ name: String) -> Bool {
        nameProof?.matches(name, partner: partnerUserID, contactID: contactID) == true
    }

    /// Return a replacement only for records that still carry a readable name.
    /// Never use an old name to overwrite an existing proof of ownership.
    static func migrated(_ data: Data, owner: UUID) throws -> Self? {
        struct LegacyName: Decodable { let name: String? }
        guard let name = try JSONDecoder().decode(LegacyName.self, from: data).name else { return nil }
        var record = try JSONDecoder().decode(Self.self, from: data)
        if record.ownsCard, record.nameProof == nil {
            let key = try PartnerContactName.keychain(for: owner).forWriting()
            record.nameProof = PartnerContactName(
                name, owner: owner, partner: record.partnerUserID, contactID: record.contactID, key: key
            )
        }
        return record
    }
}
