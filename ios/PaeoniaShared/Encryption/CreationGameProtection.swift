import CryptoKit
import Foundation

/// The HTTP gateway and the live feed use the same bindings. Game chat also
/// opens finished stories and creatures through the single-item readers.
nonisolated enum CreationGameProtection {
    typealias Row = [String: Any]

    enum Route: String {
        case start = "storyChain:start_story"
        case line = "storyChain:add_story_line"
        case title = "storyChain:name_story"
        case storyState = "storyChain:get_story_chain"
        case story = "storyChain:get_story_chain_story"
        case stories = "storyChain:get_story_chain_history"
        case part = "exquisiteCorpse:submit_exquisite_corpse_part"
        case seen = "exquisiteCorpse:mark_exquisite_corpse_reveal_seen"
        case figureState = "exquisiteCorpse:get_exquisite_corpse"
        case figure = "exquisiteCorpse:get_exquisite_corpse_figure"
        case figures = "exquisiteCorpse:get_exquisite_corpse_history"
        case favorites = "favorites:get_favorite_summaries"
    }

    static func handles(_ path: String) -> Bool {
        Route(rawValue: path) != nil
    }

    static func protect(path: String, arguments: inout Row, encryption: PaeoniaEncryption) throws {
        switch Route(rawValue: path) {
        case .start: try protectOpening(&arguments, encryption)
        case .line: try protectLine(&arguments, encryption)
        case .title: try protectTitle(&arguments, encryption)
        case .part: try protectIdea(&arguments, encryption)
        case .seen: try protectName(&arguments, encryption)
        case .none: throw ContentProtectionError.wrongContext
        default: break
        }
    }

    static func reveal(path: String, value: inout Any, encryption: PaeoniaEncryption) throws {
        if path == Route.favorites.rawValue {
            guard let rows = value as? [Row] else { throw ContentProtectionError.malformed }
            value = try rows.map { try favorite($0, encryption) }
            return
        }
        guard let row = value as? Row else { throw ContentProtectionError.malformed }
        switch Route(rawValue: path) {
        case .storyState, .story, .stories, .title:
            value = try revealStory(path: path, row: row, encryption: encryption)
        case .figureState, .figure, .figures, .seen:
            value = try revealFigure(path: path, row: row, encryption: encryption)
        case .start, .line, .part: return
        case .favorites, .none: throw ContentProtectionError.wrongContext
        }
    }

    private static func favorite(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        let kind = row["kind"] as? String
        guard kind == "story_chain_story" || kind == "corpse_figure" else { return row }
        guard var summary = row["summary"] as? Row else { throw ContentProtectionError.malformed }
        guard summary["unreadable"] == nil else { throw ContentProtectionError.wrongContext }
        if kind == "corpse_figure", !present(summary, "title") {
            guard !present(summary, "title_author") else { throw ContentProtectionError.malformed }
            return row
        }
        let target = try id(row, "target_id")
        let story = kind == "story_chain_story"
        let revision = story ? try id(summary, "title_revision") : target
        let item = Item(object: target.encryptionID, revision: revision.encryptionID, encryption: encryption)
        let title = try item.open(
            string(summary, "title"), as: story ? .title : .name, author: id(summary, "title_author"),
            read: GameHistoryRead(encryption)
        )
        summary["title"] = title ?? NSNull()
        summary["unreadable"] = title == nil
        var result = row
        result["summary"] = summary
        return result
    }

    enum Field: String {
        case openingID = "story_opening_id"
        case opening = "story_opening"
        case line = "story_line"
        case dare = "story_dare"
        case dareID = "story_dare_id"
        case title = "story_title"
        case idea = "creature_idea"
        case ideaID = "creature_idea_id"
        case name = "creature_name"

        package var audience: ContentAudience {
            self == .idea || self == .ideaID ? .gated : .shared
        }

        /// A choice from a short public list can be unique by byte length.
        package var paddedBytes: Int? {
            switch self {
            case .openingID, .dareID, .ideaID: 64
            case .opening: 256
            case .dare: 80
            case .idea: 128
            case .line, .title, .name: nil
            }
        }

        // Match the composer's GameText.isWhitespace and JavaScript's \s.
        private static let whitespace = CharacterSet.whitespacesAndNewlines
            .subtracting(CharacterSet(charactersIn: "\u{85}"))
            .union(CharacterSet(charactersIn: "\u{FEFF}"))

        package func validate(_ text: String) throws {
            guard !text.isEmpty, text == text.trimmingCharacters(in: Self.whitespace) else {
                throw ContentProtectionError.malformed
            }
            let count = text.unicodeScalars.count
            switch self {
            case .line:
                guard (2...240).contains(count) else { throw ContentProtectionError.malformed }
            case .title, .name:
                guard count <= 40 else { throw ContentProtectionError.malformed }
            case .dare:
                guard (2...20).contains(count), text.unicodeScalars.allSatisfy(CharacterSet.letters.contains) else {
                    throw ContentProtectionError.malformed
                }
            default: break
            }
        }
    }

    struct Item {
        package let object: String
        package let revision: String
        package let encryption: PaeoniaEncryption

        package init(object: String, revision: String, encryption: PaeoniaEncryption) {
            self.object = object
            self.revision = revision
            self.encryption = encryption
        }

        package func binding(_ field: Field) -> ContentBinding {
            ContentBinding(field.rawValue, object: object, revision: revision, audience: field.audience)
        }

        package func seal(_ value: String, as field: Field) throws -> String {
            try field.validate(value)
            var text = value
            if let width = field.paddedBytes {
                let padding = width - text.utf8.count
                guard padding >= 0 else { throw ContentProtectionError.malformed }
                text += String(repeating: " ", count: padding)
            }
            return try encryption.sealText(text, for: binding(field))
        }

        package func open(
            _ value: String, as field: Field, author: UUID, read: GameHistoryRead? = nil
        ) throws -> String? {
            var text: String
            if let read {
                guard let opened = try read.text(value, for: binding(field), author: author) else { return nil }
                text = opened
            } else {
                text = try encryption.openText(value, for: binding(field), author: author)
            }
            if let width = field.paddedBytes {
                guard text.utf8.count == width else { throw ContentProtectionError.malformed }
                while text.last == " " { text.removeLast() }
            }
            try field.validate(text)
            return text
        }
    }

    static func id(_ row: Row, _ key: String) throws -> UUID {
        guard let result = try UUID(uuidString: string(row, key)) else { throw ContentProtectionError.malformed }
        return result
    }

    static func string(_ row: Row, _ key: String) throws -> String {
        guard let result = row[key] as? String else { throw ContentProtectionError.malformed }
        return result
    }

    static func present(_ row: Row, _ key: String) -> Bool {
        row[key] != nil && !(row[key] is NSNull)
    }

    static func verifyState(_ row: Row, _ encryption: PaeoniaEncryption) throws {
        let identity = try encryption.requireIdentity()
        guard try id(row, "couple_id") == identity.coupleID,
              try id(row, "user_id") == identity.userID,
              try id(row, "partner_user_id") == identity.partnerID else {
            throw ContentProtectionError.wrongContext
        }
    }

    /// The public turn number alone would disclose the default idea. Give each
    /// entry a stable private rank for this turn, independent of server order.
    static func deck(
        _ pool: [Row], key: String, turn: String, encryption: PaeoniaEncryption
    ) throws -> [Row] {
        guard pool.count <= 2_048 else { throw ContentProtectionError.malformed }
        let secret = try encryption.authenticationCode(Data(turn.utf8), domain: "creation_deck")
        let turnKey = SymmetricKey(data: Data(secret.utf8))
        var ids = Set<String>()
        let ranked = try pool.map { entry in
            let entryID = try string(entry, key)
            guard ids.insert(entryID).inserted else { throw ContentProtectionError.malformed }
            let rank = HMAC<SHA256>.authenticationCode(for: Data(entryID.utf8), using: turnKey)
            return (entry: entry, rank: rank)
        }
        return ranked.sorted { $0.rank.lexicographicallyPrecedes($1.rank) }.map(\.entry)
    }
}
