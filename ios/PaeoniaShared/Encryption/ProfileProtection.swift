import Foundation

/// Account names and partner nicknames on an encrypted account. The owner's name is personal
/// (`profile_name`, object user, revision `name_revision`). The partner reads a shared copy
/// (`shared_profile_name`, revision `<name_revision>:<epoch>`) that the owner adds once the pair is
/// verified. A nickname is personal to the person who chose it (`partner_nickname`, object couple).
/// Bootstrap reads (launch, access) show no name while keys are locked or the pair is unverified,
/// never ciphertext and never a plaintext value the server supplies.
package nonisolated enum ProfileProtection {
    package typealias Row = [String: Any]

    private static let profilePaths: Set<String> = [
        "identity:ensure_current_user", "identity:launch", "identity:complete_profile_onboarding",
        "identity:update_own_profile", "identity:set_own_provider_profile_photo",
    ]
    private static let nicknamePath = "partnerNickname:set_partner_nickname"
    private static let accessPath = "access:get_access_snapshot"

    package static func handles(_ path: String) -> Bool {
        profilePaths.contains(path) || path == nicknamePath || path == accessPath
    }

    package static func protect(path: String, arguments: inout [String: Any], encryption: PaeoniaEncryption) throws {
        switch path {
        case "identity:launch", "identity:ensure_current_user":
            arguments["p_private_client"] = true
        case "identity:update_own_profile":
            guard let raw = arguments["p_display_name"] as? String else { throw ContentProtectionError.malformed }
            let revision = try optionalID(arguments["p_name_revision"]) ?? UUID()
            let sealed = try sealedName(chosenName(raw), revision: revision, encryption: encryption)
            arguments.merge(sealed) { _, new in new }
        case nicknamePath:
            let nickname = try (arguments["p_nickname"] as? String).flatMap(normalizedNickname)
            guard let nickname else {
                arguments["p_nickname"] = NSNull()
                arguments["p_nickname_revision"] = nil
                return
            }
            guard let couple = try encryption.requireIdentity().coupleID else {
                throw ContentProtectionError.unverified
            }
            let revision = try optionalID(arguments["p_nickname_revision"]) ?? UUID()
            arguments["p_nickname"] = try encryption.sealText(nickname, for: nicknameBinding(couple, revision))
            arguments["p_nickname_revision"] = revision.encryptionID
        default:
            return
        }
    }

    package static func reveal(path: String, value: inout Any, encryption: PaeoniaEncryption) throws {
        switch path {
        case "identity:launch":
            value = try launch(value, encryption)
        case accessPath:
            value = try each(value) { try snapshot($0, encryption) }
        case nicknamePath:
            guard var row = value as? Row else { throw ContentProtectionError.malformed }
            row["partner_nickname"] = try ownNickname(row, revisionKey: "nickname_revision", encryption, strict: true)
                ?? NSNull()
            row["nickname_revision"] = nil
            value = row
        case "identity:update_own_profile":
            value = try each(value) { try ownProfile($0, encryption, strict: true) }
        default:
            guard profilePaths.contains(path) else { throw ContentProtectionError.wrongContext }
            value = try each(value) { try ownProfile($0, encryption, strict: false) }
        }
    }

    // MARK: - Names

    /// What someone types for themselves: one or two words, at most 80 characters.
    static func chosenName(_ raw: String) throws -> String {
        let words = raw.split { $0.unicodeScalars.allSatisfy(CharacterSet.whitespacesAndNewlines.contains) }
        guard (1...2).contains(words.count) else { throw ContentProtectionError.malformed }
        return try validName(words.joined(separator: " "))
    }

    /// A provider name as the server used to copy it: collapsed and cut to 80 characters.
    package static func providerName(_ raw: String?) -> String? {
        let words = (raw ?? "").split { $0.unicodeScalars.allSatisfy(CharacterSet.whitespacesAndNewlines.contains) }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: words.joined(separator: " ").unicodeScalars.prefix(80))
        let name = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        return try? validName(name)
    }

    private static func validName(_ name: String) throws -> String {
        guard !name.isEmpty, name.unicodeScalars.count <= 80, !hasControl(name),
              name == name.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw ContentProtectionError.malformed
        }
        return name
    }

    package static func normalizedNickname(_ raw: String) throws -> String? {
        let words = raw.split { $0.unicodeScalars.allSatisfy(CharacterSet.whitespacesAndNewlines.contains) }
        let nickname = words.joined(separator: " ")
        if nickname.isEmpty { return nil }
        guard nickname.unicodeScalars.count <= 30, !hasControl(nickname) else { throw ContentProtectionError.malformed }
        return nickname
    }

    private static func hasControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    // MARK: - Bindings

    static func nameBinding(_ user: UUID, _ revision: UUID) -> ContentBinding {
        ContentBinding("profile_name", object: user.encryptionID, revision: revision.encryptionID, audience: .personal)
    }

    package static func sharedNameBinding(_ user: UUID, _ revision: UUID, epoch: UUID) -> ContentBinding {
        ContentBinding(
            "shared_profile_name", object: user.encryptionID, revision: revision.encryptionID + ":" + epoch.encryptionID
        )
    }

    static func nicknameBinding(_ couple: UUID, _ revision: UUID) -> ContentBinding {
        ContentBinding(
            "partner_nickname", object: couple.encryptionID, revision: revision.encryptionID, audience: .personal
        )
    }

    /// Arguments for a new name: the owner's envelope, and the partner's copy when the pair is verified.
    package static func sealedName(
        _ name: String, revision: UUID, encryption: PaeoniaEncryption
    ) throws -> [String: Any] {
        let identity = try encryption.requireIdentity()
        var arguments: [String: Any] = [
            "p_display_name": try encryption.sealText(name, for: nameBinding(identity.userID, revision)),
            "p_name_revision": revision.encryptionID,
        ]
        if identity.coupleID != nil, identity.partnerID != nil, let epoch = identity.epochID {
            arguments["p_shared_display_name"] = try encryption.sealText(
                name, for: sharedNameBinding(identity.userID, revision, epoch: epoch)
            )
        }
        guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
        return arguments
    }

    package static func openOwnName(_ value: String, revision: UUID, encryption: PaeoniaEncryption) throws -> String {
        let user = try encryption.requireIdentity().userID
        return try validName(encryption.openText(value, for: nameBinding(user, revision), author: user))
    }

    /// True only for the owner's own authentic name sealed to a personal key this device no longer
    /// has, as after starting over or a partner-approved login. A readable name, including one kept
    /// through a rotation or a recovered earlier key, is not lost. Locked keys or tampering throw.
    package static func ownNameIsLost(_ value: String, revision: UUID, encryption: PaeoniaEncryption) throws -> Bool {
        do {
            _ = try openOwnName(value, revision: revision, encryption: encryption)
            return false
        } catch ContentProtectionError.missingKey {
            return true
        }
    }

    // MARK: - Rows

    private static func launch(_ value: Any, _ encryption: PaeoniaEncryption) throws -> Row {
        guard var row = value as? Row else { throw ContentProtectionError.malformed }
        if let profile = row["profile"] as? Row { row["profile"] = try ownProfile(profile, encryption, strict: false) }
        if let access = row["access"] as? Row { row["access"] = try snapshot(access, encryption) }
        return row
    }

    private static func ownProfile(_ source: Row, _ encryption: PaeoniaEncryption, strict: Bool) throws -> Row {
        var row = source
        row["name_revision"] = nil
        row["display_name"] = try bootstrap(strict: strict) { () -> String? in
            guard let value = source["display_name"] as? String else { return nil }
            guard value.hasPrefix("p1.") else {
                if strict { throw ContentProtectionError.malformed }
                return nil
            }
            guard try id(source, "user_id") == encryption.requireIdentity().userID else {
                throw ContentProtectionError.wrongContext
            }
            return try openOwnName(value, revision: id(source, "name_revision"), encryption: encryption)
        } ?? NSNull()
        return row
    }

    private static func snapshot(_ source: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        guard let state = source["relationship_state"] as? Row else { return source }
        var row = source
        var relationship = state
        relationship["partner_account_name"] = try bootstrap(strict: false) { try partnerName(state, encryption) }
            ?? NSNull()
        relationship["partner_nickname"] = try bootstrap(strict: false) {
            try ownNickname(state, revisionKey: "partner_nickname_revision", encryption, strict: false)
        } ?? NSNull()
        relationship["partner_name_revision"] = nil
        relationship["partner_nickname_revision"] = nil
        row["relationship_state"] = relationship
        return row
    }

    /// Readable only for the verified partner of the current couple and epoch.
    private static func partnerName(_ state: Row, _ encryption: PaeoniaEncryption) throws -> String? {
        guard let value = state["partner_account_name"] as? String, value.hasPrefix("p1.") else { return nil }
        let identity = try encryption.requireIdentity()
        guard let couple = identity.coupleID, let partner = identity.partnerID, let epoch = identity.epochID,
              try id(state, "couple_id") == couple, try id(state, "partner_user_id") == partner else {
            return nil
        }
        // An older epoch's shared copy waits for the partner to share again. Anything else must open.
        let header = try encryption.inspect(value)
        if header.binding.audience == .shared, header.couple == couple, header.epoch != epoch { return nil }
        let binding = try sharedNameBinding(partner, id(state, "partner_name_revision"), epoch: epoch)
        return try validName(encryption.openText(value, for: binding, author: partner))
    }

    private static func ownNickname(
        _ row: Row, revisionKey: String, _ encryption: PaeoniaEncryption, strict: Bool
    ) throws -> String? {
        guard let value = row["partner_nickname"] as? String else { return nil }
        guard value.hasPrefix("p1.") else {
            if strict { throw ContentProtectionError.malformed }
            return nil
        }
        let identity = try encryption.requireIdentity()
        guard let couple = identity.coupleID else { throw ContentProtectionError.unverified }
        if let rowCouple = row["couple_id"], !(rowCouple is NSNull) {
            guard try id(row, "couple_id") == couple else {
                if strict { throw ContentProtectionError.wrongContext }
                return nil
            }
        }
        let binding = try nicknameBinding(couple, id(row, revisionKey))
        let text = try encryption.openText(value, for: binding, author: identity.userID)
        guard let nickname = try normalizedNickname(text), nickname == text else {
            throw ContentProtectionError.malformed
        }
        return nickname
    }

    // MARK: - Helpers

    /// Locked keys or an unverified pair mean "no name yet". Tampering still fails.
    private static func bootstrap<T>(strict: Bool, _ body: () throws -> T?) throws -> T? {
        if strict { return try body() }
        do {
            return try body()
        } catch ContentProtectionError.locked, ContentProtectionError.missingKey, ContentProtectionError.unverified {
            return nil
        }
    }

    private static func each(_ value: Any, _ transform: (Row) throws -> Row) throws -> Any {
        if let rows = value as? [Row] { return try rows.map(transform) }
        if let row = value as? Row { return try transform(row) }
        throw ContentProtectionError.malformed
    }

    private static func id(_ row: Row, _ field: String) throws -> UUID {
        guard let string = row[field] as? String, let id = UUID(uuidString: string) else {
            throw ContentProtectionError.malformed
        }
        return id
    }

    private static func optionalID(_ value: Any?) throws -> UUID? {
        guard let value, !(value is NSNull) else { return nil }
        guard let string = value as? String, let id = UUID(uuidString: string) else {
            throw ContentProtectionError.malformed
        }
        return id
    }
}
