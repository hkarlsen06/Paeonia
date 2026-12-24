import Foundation

/// Memories, their notes, places and photo descriptions, and the plans beside them: countdowns,
/// visits, the together list and call plans. Each field is sealed for its own kind, row and
/// operation before it leaves the phone, and opened only for the row the server says it belongs to.
nonisolated enum MemoryProtection {
    typealias Row = [String: Any]

    static let memoryPaths: Set<String> = [
        "memories:create_memory", "memories:update_memory", "memories:set_memory_place",
        "memories:upsert_memory_note", "memories:get_memories", "memories:get_memory",
        "lookBack:get_look_back", "recap:get_recap_moments",
    ]
    static let paths = memoryPaths.union(planPaths)

    static func handles(_ path: String) -> Bool {
        paths.contains(path)
    }

    static func protect(path: String, arguments: inout [String: Any], encryption: PaeoniaEncryption) throws {
        switch path {
        case "memories:create_memory":
            let memory = try id(arguments, "p_memory_id")
            let revision = try id(arguments, "p_client_operation_id")
            try TextField.memoryTitle.seal(&arguments, "p_title", object: memory, revision: revision, encryption)
            try TextField.memoryNote.sealOptional(
                &arguments, "p_note_body", object: memory, revision: revision, encryption
            )
            try sealPlace(&arguments, "memory_place", object: memory, revision: revision, encryption)
        case "memories:update_memory":
            let memory = try id(arguments, "p_memory_id")
            let revision = try id(arguments, "p_client_operation_id")
            try TextField.memoryTitle.seal(&arguments, "p_title", object: memory, revision: revision, encryption)
            try sealDescriptions(&arguments, revision: revision, encryption)
        case "memories:set_memory_place":
            let memory = try id(arguments, "p_memory_id")
            let revision = try id(arguments, "p_client_operation_id")
            try sealPlace(&arguments, "memory_place", object: memory, revision: revision, encryption)
        case "memories:upsert_memory_note":
            let memory = try id(arguments, "p_memory_id")
            let revision = try id(arguments, "p_client_operation_id")
            try TextField.memoryNote.seal(&arguments, "p_body", object: memory, revision: revision, encryption)
        case "memories:get_memories", "memories:get_memory", "lookBack:get_look_back", "recap:get_recap_moments":
            return
        default: try protectPlan(path: path, arguments: &arguments, encryption: encryption)
        }
    }

    static func reveal(path: String, value: inout Any, encryption: PaeoniaEncryption) throws {
        switch path {
        case "memories:get_memory", "memories:get_memories":
            value = try revealMemories(value, single: path == "memories:get_memory", encryption)
        case "lookBack:get_look_back":
            guard var page = value as? Row, let item = page["item"] else { throw ContentProtectionError.malformed }
            page["item"] = try lookBackItem(item, encryption)
            value = page
        case "recap:get_recap_moments":
            guard let items = value as? [Any] else { throw ContentProtectionError.malformed }
            value = try items.map { try lookBackItem($0, encryption) }
        case "memories:create_memory", "memories:update_memory", "memories:set_memory_place",
             "memories:upsert_memory_note":
            return
        default: try revealPlan(path: path, value: &value, encryption: encryption)
        }
    }

    private static func revealMemories(_ value: Any, single: Bool, _ encryption: PaeoniaEncryption) throws -> Any {
        if single {
            if value is NSNull { return value }
            guard let row = value as? Row else { throw ContentProtectionError.malformed }
            return try memory(row, encryption)
        }
        guard let rows = value as? [Row] else { throw ContentProtectionError.malformed }
        return try rows.map { try memory($0, encryption) }
    }
}

// MARK: - Fields

nonisolated extension MemoryProtection {
    /// A protected text field: its binding kind and the most Unicode scalars it holds.
    package struct TextField: Sendable {
        package let kind: String
        package let limit: Int

        package init(kind: String, limit: Int) {
            self.kind = kind
            self.limit = limit
        }

        package static let memoryTitle = TextField(kind: "memory_title", limit: 160)
        static let memoryNote = TextField(kind: "memory_note", limit: 4_000)
        static let countdownTitle = TextField(kind: "countdown_title", limit: 40)
        static let togetherItem = TextField(kind: "together_item", limit: 80)
        static let callPlanTitle = TextField(kind: "call_plan_title", limit: 40)

        package func binding(object: UUID, revision: UUID) -> ContentBinding {
            ContentBinding(kind, object: object.encryptionID, revision: revision.encryptionID)
        }

        package func normalized(_ value: Any?) throws -> String {
            guard let raw = value as? String else { throw ContentProtectionError.malformed }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            try validate(text)
            return text
        }

        package func validate(_ text: String) throws {
            guard !text.isEmpty, text.unicodeScalars.count <= limit else { throw ContentProtectionError.malformed }
        }

        package func seal(
            _ arguments: inout Row, _ key: String, object: UUID, revision: UUID, operation: UUID? = nil,
            _ encryption: PaeoniaEncryption
        ) throws {
            let text = try normalized(arguments[key])
            arguments[key] = try encryption.sealText(
                text, for: binding(object: object, revision: revision), operation: operation
            )
        }

        func sealOptional(
            _ arguments: inout Row, _ key: String, object: UUID, revision: UUID, _ encryption: PaeoniaEncryption
        ) throws {
            guard let value = arguments[key], !(value is NSNull) else { return }
            guard let raw = value as? String else { throw ContentProtectionError.malformed }
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                arguments[key] = NSNull()
                return
            }
            try seal(&arguments, key, object: object, revision: revision, encryption)
        }

        package func open(
            _ value: Any?, object: UUID, revision: UUID, authors: [UUID], _ encryption: PaeoniaEncryption
        ) throws -> String {
            guard let sealed = value as? String else { throw ContentProtectionError.malformed }
            let author = try encryption.inspect(sealed).author
            guard authors.contains(author) else { throw ContentProtectionError.wrongContext }
            let text = try encryption.openText(sealed, for: binding(object: object, revision: revision), author: author)
            try validate(text)
            return text
        }
    }

    /// Both partners, the people who can have written a shared field.
    package static func members(_ encryption: PaeoniaEncryption) throws -> [UUID] {
        let identity = try encryption.requireIdentity()
        guard let partner = identity.partnerID else { throw ContentProtectionError.unverified }
        return [identity.userID, partner]
    }

    package static func id(_ row: Row, _ field: String) throws -> UUID {
        guard let string = row[field] as? String, let id = UUID(uuidString: string) else {
            throw ContentProtectionError.malformed
        }
        return id
    }

    static func requireCouple(_ row: Row, _ encryption: PaeoniaEncryption) throws {
        guard try id(row, "couple_id") == encryption.requireIdentity().coupleID else {
            throw ContentProtectionError.wrongContext
        }
    }
}

// MARK: - Places

nonisolated extension MemoryProtection {
    /// `p_place` holds a place object, null to remove it, or nothing to leave it. A place is sealed whole.
    static func sealPlace(
        _ arguments: inout [String: Any], _ kind: String, object: UUID, revision: UUID, _ encryption: PaeoniaEncryption
    ) throws {
        guard let value = arguments["p_place"], !(value is NSNull) else { return }
        guard let place = value as? Row else { throw ContentProtectionError.malformed }
        let clean = try validatedPlace(place)
        let data = try JSONSerialization.data(withJSONObject: clean, options: [.sortedKeys, .withoutEscapingSlashes])
        guard data.count <= 1_024 else { throw ContentProtectionError.malformed }
        arguments["p_place"] = try encryption.seal(
            data, for: ContentBinding(kind, object: object.encryptionID, revision: revision.encryptionID)
        )
    }

    package static func openPlace(
        _ row: inout Row, _ kind: String, object: UUID, _ encryption: PaeoniaEncryption
    ) throws {
        guard row["place"] is NSNull || row["place"] == nil else { throw ContentProtectionError.wrongContext }
        guard let sealed = row["sealed_place"] else {
            guard row["place_revision"] == nil else { throw ContentProtectionError.malformed }
            return
        }
        guard let wire = sealed as? String else { throw ContentProtectionError.malformed }
        let revision = try id(row, "place_revision")
        let author = try encryption.inspect(wire).author
        guard try members(encryption).contains(author) else { throw ContentProtectionError.wrongContext }
        let data = try encryption.open(
            wire, for: ContentBinding(kind, object: object.encryptionID, revision: revision.encryptionID),
            author: author
        )
        guard data.count <= 1_024, let place = try JSONSerialization.jsonObject(with: data) as? Row else {
            throw ContentProtectionError.malformed
        }
        row["place"] = try validatedPlace(place)
        row["sealed_place"] = nil
        row["place_revision"] = nil
    }

    /// The same rules the server applies to a readable place.
    static func validatedPlace(_ place: Row) throws -> Row {
        guard let rawName = place["name"] as? String,
              let latitude = (place["latitude"] as? NSNumber)?.doubleValue,
              let longitude = (place["longitude"] as? NSNumber)?.doubleValue,
              latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            throw ContentProtectionError.malformed
        }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.unicodeScalars.count <= 160 else { throw ContentProtectionError.malformed }
        var clean: Row = ["name": name, "latitude": latitude, "longitude": longitude]
        if let city = (place["city"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !city.isEmpty {
            guard city.unicodeScalars.count <= 120 else { throw ContentProtectionError.malformed }
            clean["city"] = city
        }
        if let code = (place["country_code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !code.isEmpty {
            guard code.count == 2, code.unicodeScalars.allSatisfy({ (65...90).contains($0.value) }) else {
                throw ContentProtectionError.malformed
            }
            clean["country_code"] = code
        }
        return clean
    }
}

// MARK: - Memories

nonisolated extension MemoryProtection {
    /// An edited description is sealed for its photo's asset id and the edit's operation. Blank clears it.
    static func sealDescriptions(_ arguments: inout Row, revision: UUID, _ encryption: PaeoniaEncryption) throws {
        guard let value = arguments["p_photo_descriptions"], !(value is NSNull) else { return }
        guard let descriptions = value as? [Row] else { throw ContentProtectionError.malformed }
        arguments["p_photo_descriptions"] = try descriptions.map { description in
            var output = description
            guard let text = (description["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw ContentProtectionError.malformed
            }
            output["text"] = text.isEmpty ? "" : try MediaDescriptionProtection.seal(
                text, object: id(description, "media_asset_id"), revision: revision, encryption: encryption
            )
            return output
        }
    }
}
