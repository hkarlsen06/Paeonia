import Foundation

/// A legacy page is an instruction to encrypt old data of unknown provenance.
/// It can never issue normal writes, approve a device, sign a call or label a
/// private value as shared. The server independently checks the same source.
nonisolated struct LegacyImportPage: Decodable, Sendable {
    struct Field: Decodable, Sendable {
        let kind: String
        let object: String
        let revision: String
        let audience: ContentAudience
        let value: String
        let encoding: String?
    }

    let source: String
    let done: Bool
    let stamp: String
    let fields: [Field]
    let converted: Int
    let unavailable: Int

    private struct Rule: Sendable {
        let sources: Set<String>
        let audience: ContentAudience
        let bytes: Int
        let binary: Bool
        let fixed: Bool

        init(_ source: String, _ audience: ContentAudience, _ bytes: Int, binary: Bool = false) {
            self.init([source], audience, bytes, binary: binary, fixed: false)
        }

        init(
            _ sources: Set<String>, _ audience: ContentAudience, _ bytes: Int, binary: Bool = false, fixed: Bool = true
        ) {
            self.sources = sources
            self.audience = audience
            self.bytes = bytes
            self.binary = binary
            self.fixed = fixed
        }

        func payload(for field: Field) throws -> Data {
            let bytes: Data
            if binary {
                guard let decoded = Data(base64Encoded: field.value),
                      decoded.base64EncodedString() == field.value else {
                    throw ContentProtectionError.malformed
                }
                bytes = decoded
            } else {
                bytes = Data(field.value.utf8)
            }
            guard bytes.count <= self.bytes, !fixed || bytes.count == self.bytes else {
                throw ContentProtectionError.malformed
            }
            return bytes
        }

        func permits(_ field: Field, source: String, owner: EncryptionIdentity) -> Bool {
            guard sources.contains(source) else { return false }
            if field.kind == "board_mark" {
                return field.audience == (owner.coupleID == nil ? .personal : .shared)
            }
            return field.audience == audience
        }
    }

    private static let rules: [String: Rule] = [
        "profile_name": Rule("profiles", .personal, 320),
        "partner_nickname": Rule("couple_members", .personal, 120),
        "thread_body": Rule("thread_messages", .shared, 16_000),
        "reaction": Rule("reactions", .shared, 96),
        "note": Rule("couple_notes", .shared, 480),
        "story_caption": Rule("stories", .shared, 800),
        "memory_title": Rule("memories", .shared, 640),
        "memory_place": Rule("memories", .shared, 1_024),
        "memory_note": Rule("memory_notes", .shared, 16_000),
        "visit_place": Rule("visits", .shared, 1_024),
        "together_item": Rule("together_list_items", .shared, 320),
        "countdown_title": Rule("countdowns", .shared, 160),
        "call_plan_title": Rule("call_plans", .shared, 160),
        "daily_text": Rule("daily_question_answers", .gated, 8_000),
        "daily_partner": Rule("daily_question_answers", .gated, 36),
        "daily_option": Rule("daily_question_answers", .gated, 1),
        "daily_media": Rule("daily_question_answers", .gated, 1),
        "media_description": Rule("daily_question_answers", .gated, 8_000),
        "first_day_answer": Rule("first_day_drafts", .personal, 8_000),
        "letter_body": Rule("letters", .gated, 8_000),
        "letter_template": Rule("letters", .gated, 16),
        "board_stake": Rule(["board_games", "board_games_previous", "board_game_history"], .shared, 240, fixed: false),
        "board_mark": Rule("board_game_marks", .shared, 49_152, binary: true),
        "draw_guess_word": Rule(["game_moves"], .shared, 160),
        "draw_guess_guess": Rule(["game_guesses"], .shared, 160),
        "mind_meld_word": Rule(["mind_meld_words"], .gated, 128),
        "consensio_topic": Rule(["consensio_rounds"], .shared, 768),
        "consensio_spot": Rule(["consensio_rounds"], .gated, 3),
        "consensio_guess": Rule(["consensio_rounds"], .shared, 3),
        "guess_spot": Rule(["guess_my_spot_rounds"], .gated, 1_024),
        "guess_spot_guess": Rule(["guess_my_spot_rounds"], .shared, 64),
        "piccante_tile": Rule(["piccante_games", "piccante_results"], .gated, 17, binary: true),
        "piccante_chili": Rule(["piccante_games", "piccante_results"], .gated, 17, binary: true),
        "piccante_interrupted": Rule(["piccante_retired_hides"], .personal, 512),
        "piccante_note": Rule(["piccante_games", "piccante_results"], .gated, 240),
        "story_opening_id": Rule(["story_chain_stories"], .shared, 64),
        "story_opening": Rule(["story_chain_stories"], .shared, 256),
        "story_line": Rule("story_chain_stories", .shared, 960),
        "story_dare_id": Rule(["story_chain_stories"], .shared, 64),
        "story_dare": Rule(["story_chain_stories"], .shared, 80),
        "story_title": Rule("story_chain_stories", .shared, 160),
        "creature_name": Rule("exquisite_corpse_figures", .shared, 160),
        "creature_idea_id": Rule(["exquisite_corpse_parts"], .gated, 64),
        "creature_idea": Rule(["exquisite_corpse_parts"], .gated, 128)
    ]

    func replacements(for owner: EncryptionIdentity, using encryption: PaeoniaEncryption) throws -> [String] {
        guard converted >= 0, unavailable >= 0, done == (source == "finished"),
              done ? fields.isEmpty : Self.rules.values.contains(where: { $0.sources.contains(source) }),
              fields.count <= 96, stamp.utf8.count == 64,
              stamp.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw ContentProtectionError.malformed
        }
        var used = Set<String>()
        return try fields.map { field in
            try Task.checkCancellation()
            guard try encryption.requireIdentity() == owner else { throw ContentProtectionError.revoked }
            guard let rule = Self.rules[field.kind], rule.permits(field, source: source, owner: owner),
                  field.encoding == (rule.binary ? "base64" : nil),
                  !field.value.isEmpty, !field.value.hasPrefix("p1."),
                  used.insert("\(field.kind).\(field.object).\(field.revision)").inserted else {
                throw ContentProtectionError.wrongContext
            }
            switch field.kind {
            case "profile_name", "note", "board_mark":
                guard field.object == owner.userID.encryptionID else { throw ContentProtectionError.wrongContext }
            case "partner_nickname":
                guard field.object == owner.coupleID?.encryptionID else { throw ContentProtectionError.wrongContext }
            default:
                break
            }
            let binding = ContentBinding(
                field.kind, object: field.object, revision: field.revision, audience: field.audience
            )
            return try encryption.sealImported(rule.payload(for: field), for: binding)
        }
    }
}

nonisolated struct LegacyImportProgress: Equatable, Sendable {
    var converted = 0
    var processingFiles = false
}

nonisolated extension PaeoniaConvexClient {
    private struct WriteLegacyPage: Encodable {
        let proof: String
        let stamp: String
        let values: [String]
    }

    private struct FinishLegacyImport: Encodable {
        let proof: String
        let unavailableFiles: Int

        enum CodingKeys: String, CodingKey {
            case proof
            case unavailableFiles = "unavailable_files"
        }
    }

    private struct LegacyImportReceipt: Decodable {
        let unavailable: Int
    }

    /// A dropped response needs no plaintext or key journal. Starting again
    /// reads the last committed checkpoint from the current verified scope.
    @concurrent
    func importEarlierData(
        for owner: EncryptionIdentity,
        progress: @escaping @MainActor @Sendable (LegacyImportProgress) -> Void
    ) async throws -> Int {
        func proof(_ action: String) throws -> String {
            try Task.checkCancellation()
            guard try encryption.requireIdentity() == owner else { throw ContentProtectionError.revoked }
            return try LegacyAuthorization.proof(action, encryption: encryption)
        }
        try await mutation("legacyImport:begin", args: ["proof": proof("begin")])
        var seen = Set<String>()
        while true {
            let page: LegacyImportPage = try await query("legacyImport:read_page", args: ["proof": proof("read")])
            guard seen.insert(page.stamp).inserted else { throw ContentProtectionError.staleRevision }
            let values = try page.replacements(for: owner, using: encryption)
            await progress(.init(converted: page.converted, processingFiles: page.done))
            if page.done { break }
            let commit = try WriteLegacyPage(proof: proof("commit:" + page.stamp), stamp: page.stamp, values: values)
            try await mutation("legacyImport:commit_page", args: commit)
        }
        let files = try await importLegacyMedia()
        let finish = try FinishLegacyImport(proof: proof("finish:\(files)"), unavailableFiles: files)
        let receipt: LegacyImportReceipt = try await mutation("legacyImport:finish", args: finish)
        guard try encryption.requireIdentity() == owner, receipt.unavailable >= 0 else {
            throw ContentProtectionError.revoked
        }
        return receipt.unavailable
    }
}
