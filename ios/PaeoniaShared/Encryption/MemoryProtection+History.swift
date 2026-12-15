import Foundation

nonisolated extension MemoryProtection {
    /// Only a verified open can mark a read as unavailable. A missing key for one field never
    /// exempts the remaining fields (or later rows) from their own context and signature checks.
    struct HistoryRead {
        private(set) var unavailable = false

        init(_ row: Row) throws {
            guard row["unreadable"] == nil else { throw ContentProtectionError.wrongContext }
        }

        mutating func verify(_ open: () throws -> Void) throws {
            do {
                try open()
            } catch ContentProtectionError.missingKey {
                unavailable = true
            }
        }
    }

    /// How a row reads when its key is missing: each private field gets its placeholder and each of
    /// its revisions goes. The server sends a legacy row its import has not reached in the same
    /// shape, marked `legacy_withheld: true`. Only that exact shape reads as unavailable. A marker
    /// that is not `true`, or a withheld row that still carries a private field, fails the read.
    struct Unavailable: Sendable {
        enum Placeholder: Sendable {
            case null, blank, list

            var value: Any {
                switch self {
                case .null: NSNull()
                case .blank: ""
                case .list: [Any]()
                }
            }

            /// What the server sends for a withheld field: nothing, null, or an empty list.
            func isCleared(_ value: Any?) -> Bool {
                guard let value else { return true }
                return self == .list ? (value as? [Any])?.isEmpty == true : value is NSNull
            }
        }

        let placeholders: [String: Placeholder]
        let revisions: [String]

        static let memory = Unavailable(
            placeholders: [
                "title": .null, "place": .null, "own_note_body": .null, "partner_note_body": .null,
                "thread_id": .null, "call": .null,
                "memory_media_ids": .list, "media_asset_ids": .list, "memory_media_states": .list,
            ],
            revisions: [
                "title_revision", "title_object", "sealed_place", "place_revision",
                "own_note_body_revision", "partner_note_body_revision",
            ]
        )
        static let lookBackMemory = Unavailable(
            placeholders: ["title": .blank, "photo_media_asset_id": .null],
            revisions: ["title_revision", "title_object"]
        )
        static let title = Unavailable(placeholders: ["title": .blank], revisions: ["title_revision"])
        static let place = Unavailable(placeholders: ["place": .null], revisions: ["sealed_place", "place_revision"])

        func redact(_ row: inout Row) {
            row["unreadable"] = true
            row["legacy_withheld"] = nil
            for (key, placeholder) in placeholders { row[key] = placeholder.value }
            for key in revisions { row[key] = nil }
        }

        /// The local unavailable row for a withheld one, or nil when the server did not withhold it.
        func withheld(_ row: Row) throws -> Row? {
            guard let marker = row["legacy_withheld"] else { return nil }
            guard let flag = marker as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue,
                  row["unreadable"] == nil, revisions.allSatisfy({ row[$0] == nil }),
                  placeholders.allSatisfy({ $0.value.isCleared(row[$0.key]) }) else {
                throw ContentProtectionError.wrongContext
            }
            var output = row
            redact(&output)
            return output
        }
    }

    static func memory(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        try requireCouple(row, encryption)
        let memoryID = try id(row, "memory_id")
        if let withheld = try Unavailable.memory.withheld(row) { return withheld }
        var read = try HistoryRead(row)
        var output = row
        try read.verify { try openTitle(&output, memory: memoryID, encryption) }
        try read.verify { try openPlace(&output, "memory_place", object: memoryID, encryption) }
        try read.verify { try openNote(&output, own: true, memory: memoryID, encryption) }
        try read.verify { try openNote(&output, own: false, memory: memoryID, encryption) }
        if let states = row["memory_media_states"] {
            guard let media = states as? [Row] else { throw ContentProtectionError.malformed }
            output["memory_media_states"] = try media.map { state in
                var photo = state
                try read.verify { try openDescription(&photo, encryption) }
                return photo
            }
        }
        if read.unavailable { Unavailable.memory.redact(&output) }
        return output
    }

    private static func openTitle(_ row: inout Row, memory: UUID, _ encryption: PaeoniaEncryption) throws {
        guard let title = row["title"], !(title is NSNull) else {
            guard row["title_revision"] == nil, row["title_object"] == nil,
                  row["moderation_status"] as? String != "visible" || row["deleted_at"] is String else {
                throw ContentProtectionError.malformed
            }
            return
        }
        let object = row["title_object"] == nil || row["title_object"] is NSNull
            ? memory : try id(row, "title_object")
        let revision = try id(row, "title_revision")
        // When both phones saved a call that had a hidden memory, the
        // signed creation operation is the one possible replacement id.
        guard object == memory || revision == memory else { throw ContentProtectionError.wrongContext }
        row["title"] = try TextField.memoryTitle.open(
            title, object: object, revision: revision, authors: members(encryption), encryption
        )
        row["title_revision"] = nil
        row["title_object"] = nil
    }

    private static func openNote(
        _ row: inout Row, own: Bool, memory: UUID, _ encryption: PaeoniaEncryption
    ) throws {
        let key = own ? "own_note_body" : "partner_note_body"
        let revision = "\(key)_revision"
        guard let body = row[key], !(body is NSNull) else {
            guard row[revision] == nil else { throw ContentProtectionError.malformed }
            return
        }
        let identity = try encryption.requireIdentity()
        let author = own ? identity.userID : try id(row, "partner_note_user_id")
        guard own || author == identity.partnerID else { throw ContentProtectionError.wrongContext }
        row[key] = try TextField.memoryNote.open(
            body, object: memory, revision: id(row, revision), authors: [author], encryption
        )
        // An authenticated owner note was written independently of a visit join.
        if !own { row[revision] = nil }
    }

    private static func openDescription(_ state: inout Row, _ encryption: PaeoniaEncryption) throws {
        guard let value = state["accessibility_text"], !(value is NSNull) else { return }
        guard let sealed = value as? String else { throw ContentProtectionError.malformed }
        let author = try id(state, "owner_user_id")
        guard try members(encryption).contains(author) else { throw ContentProtectionError.wrongContext }
        state["accessibility_text"] = try MediaDescriptionProtection.open(
            sealed, object: id(state, "media_asset_id"), author: author, encryption: encryption
        )
    }

    static func lookBackItem(_ value: Any, _ encryption: PaeoniaEncryption) throws -> Any {
        guard !(value is NSNull) else { return value }
        guard var item = value as? Row else { throw ContentProtectionError.malformed }
        guard let memory = item["memory"], !(memory is NSNull) else { return item }
        guard var output = memory as? Row else { throw ContentProtectionError.malformed }
        let memoryID = try id(output, "memory_id")
        if let withheld = try Unavailable.lookBackMemory.withheld(output) {
            item["memory"] = withheld
            return item
        }
        guard output["title_revision"] is String else { throw ContentProtectionError.wrongContext }
        var read = try HistoryRead(output)
        try read.verify { try openTitle(&output, memory: memoryID, encryption) }
        if read.unavailable { Unavailable.lookBackMemory.redact(&output) }
        item["memory"] = output
        return item
    }
}
