import Foundation

package nonisolated enum MediaDescriptionProtection {
    package static func seal(
        _ value: String, object: UUID, revision: UUID, encryption: PaeoniaEncryption, personal: Bool = false
    ) throws -> String {
        try encryption.sealText(
            normalized(value), for: binding(object, revision, personal: personal)
        )
    }

    package static func grant(
        _ value: String, object: UUID, revision: UUID, encryption: PaeoniaEncryption
    ) throws -> String {
        try encryption.sealGrantText(normalized(value), for: binding(object, revision, personal: false))
    }

    private static func normalized(_ value: String) throws -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.unicodeScalars.count <= 2_000 else { throw ContentProtectionError.malformed }
        return text
    }

    private static func binding(_ object: UUID, _ revision: UUID, personal: Bool) -> ContentBinding {
        ContentBinding(
            "media_description", object: object.encryptionID, revision: revision.encryptionID,
            audience: personal ? .personal : .gated
        )
    }

    package static func open(
        _ value: String, object: UUID, author: UUID?, encryption: PaeoniaEncryption,
        revision: UUID? = nil, personal: Bool = false
    ) throws -> String {
        guard value.utf8.count <= 12_000,
              let signedRevision = try UUID(uuidString: encryption.inspect(value).binding.revision) else {
            throw ContentProtectionError.malformed
        }
        let expected = binding(object, revision ?? signedRevision, personal: personal)
        let text = try encryption.openText(value, for: expected, author: author)
        guard text.unicodeScalars.count <= 2_000 else { throw ContentProtectionError.malformed }
        return text
    }
}
