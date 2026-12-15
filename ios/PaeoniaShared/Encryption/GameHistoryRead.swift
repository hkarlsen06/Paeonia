import Foundation

/// One result may contain several independently signed choices. Check them
/// all, even when an earlier choice belongs to a key lost in a reset.
nonisolated final class GameHistoryRead {
    let encryption: PaeoniaEncryption
    private let generation: UInt64
    private var unavailable = false

    init(_ encryption: PaeoniaEncryption) {
        self.encryption = encryption
        generation = encryption.accessGeneration
    }

    func open(_ wire: String, for binding: ContentBinding, author: UUID) throws -> Data? {
        try field(wire) { try encryption.open(wire, for: binding, author: author) }
    }

    private func field<T>(_ wire: String, _ read: () throws -> T) throws -> T? {
        do {
            return try read()
        } catch ContentProtectionError.missingKey {
            // open verifies the binding, signature and author before looking
            // up the key. A missing *current* relationship key is an error.
            let identity = try encryption.requireIdentity()
            let header = try encryption.inspect(wire)
            if header.binding.audience != .personal {
                guard let epoch = identity.epochID, header.epoch != epoch else {
                    throw ContentProtectionError.missingKey
                }
            }
            unavailable = true
            return nil
        }
    }

    func text(_ wire: String, for binding: ContentBinding, author: UUID) throws -> String? {
        try field(wire) { try encryption.openText(wire, for: binding, author: author) }
    }

    func description(_ wire: String, object: UUID, author: UUID) throws -> String? {
        try field(wire) {
            try MediaDescriptionProtection.open(wire, object: object, author: author, encryption: encryption)
        }
    }

    func requireComplete() throws {
        guard generation == encryption.accessGeneration else { throw ContentProtectionError.revoked }
        guard !unavailable else { throw ContentProtectionError.missingKey }
    }

    /// Only disposable previews and finished results can disappear. In an
    /// active turn, absence could let the player replace an existing choice.
    func result<T>(_ value: T, finished: Bool = true) throws -> T? {
        if finished, unavailable {
            guard generation == encryption.accessGeneration else { throw ContentProtectionError.revoked }
            return nil
        }
        try requireComplete()
        return value
    }
}

/// A legacy result can be incomplete while each author imports their own fields.
/// Only accept an explicit, empty skeleton. A marker on a signed field must
/// never turn a failed integrity check into a skipped result.
nonisolated struct WithheldGame {
    typealias Row = [String: Any]
    private static let lists: Set<String> = ["attempts", "guesses", "rounds", "bites", "chilis", "lines", "parts"]
    private let players: Set<UUID>

    init?(
        _ row: Row, _ encryption: PaeoniaEncryption, keeping fields: @autoclosure () -> Set<String>,
        clearing privateFields: @autoclosure () -> Set<String>,
        id: String? = "id"
    ) throws {
        guard let marker = row["legacy_withheld"] else { return nil }
        guard let flag = marker as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue else {
            throw ContentProtectionError.wrongContext
        }
        let identity = try encryption.requireIdentity()
        guard let partner = identity.partnerID, identity.coupleID != nil, identity.epochID != nil else {
            throw ContentProtectionError.unverified
        }
        players = [identity.userID, partner]
        try check(row, keeping: fields().union(["legacy_withheld"]), clearing: privateFields(), id: id)
    }

    /// Nested parts are bare metadata too. The marker belongs only to the whole result.
    func check(
        _ row: Row, keeping fields: Set<String>, clearing privateFields: Set<String>, id: String? = "id"
    ) throws {
        if let id { _ = try uuid(row[id]) }
        for (field, value) in row where field != id {
            if privateFields.contains(field) {
                guard value is NSNull else { throw ContentProtectionError.wrongContext }
                continue
            }
            guard fields.contains(field) else { throw ContentProtectionError.wrongContext }
            try checkMetadata(field, value)
        }
    }

    private func checkMetadata(_ field: String, _ value: Any) throws {
        if Self.lists.contains(field) {
            // The game reader checks each entry, or requires an empty list.
            guard value is [Any] else { throw ContentProtectionError.wrongContext }
        } else if field == "user_id" || field.hasSuffix("_user_id"), !(value is NSNull) {
            guard try players.contains(uuid(value)) else { throw ContentProtectionError.wrongContext }
        } else if !(value is NSNull || value is String || value is NSNumber) {
            throw ContentProtectionError.wrongContext
        }
    }

    func requireOpponents(_ first: Any?, _ second: Any?) throws {
        guard try Set([uuid(first), uuid(second)]) == players else { throw ContentProtectionError.wrongContext }
    }

    private func uuid(_ value: Any?) throws -> UUID {
        guard let text = value as? String, let id = UUID(uuidString: text) else {
            throw ContentProtectionError.malformed
        }
        return id
    }

    /// Preserve the star and its ordering. The same local unavailable state
    /// is used for a signed title whose old key was lost.
    static func favorite(_ row: Row, summary: Row, _ encryption: PaeoniaEncryption) throws -> Row? {
        guard let hidden = try WithheldGame(
            summary, encryption, keeping: ["number", "occurred_at"], clearing: [
                "title", "question_id", "prompt_en", "prompt_nb", "author_user_id", "answer_text", "option_en",
                "option_nb", "media_kind", "selected_user_id", "media_asset_id", "bounds",
            ], id: nil
        ) else { return nil }
        _ = try hidden.uuid(row["target_id"])
        guard summary["title"] is NSNull, summary["occurred_at"] is String,
              let number = summary["number"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let ordinal = Int(exactly: number.doubleValue), ordinal > 0 else {
            throw ContentProtectionError.wrongContext
        }
        var result = row
        var sanitized = summary
        sanitized["legacy_withheld"] = nil
        sanitized["unreadable"] = true
        result["summary"] = sanitized
        return result
    }
}
