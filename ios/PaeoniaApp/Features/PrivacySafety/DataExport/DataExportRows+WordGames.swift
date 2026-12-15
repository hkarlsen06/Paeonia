import Foundation

nonisolated extension DataExportRows {
    func readWordGame(_ table: String, row: inout Row, missing: Missing) throws {
        switch table {
        case "mind_meld_words":
            try own(row, "user_id")
            guard row["word"] == nil, row["word_tags"] == nil, row["match_key"] == nil else {
                throw DataExportServiceError.integrity
            }
            if let wire = row.removeValue(forKey: "sealed_word") {
                let field = try Field("mind_meld_word", id(row, "round_id"), id(row, "word_revision"), audience: .gated)
                row["word"] = wire
                try text("word", field, row: &row, missing: missing)
                trimPadding("word", row: &row)
            }
            row["word_revision"] = nil
        case "consensio_games":
            if row["choices"] != nil { try own(row, "turn_user_id") }
        case "consensio_rounds":
            try readConsensio(row: &row, missing: missing)
        default:
            throw DataExportServiceError.integrity
        }
    }

    private func readConsensio(row: inout Row, missing: Missing) throws {
        let hidden = ["subject", "left_end", "right_end", "topic_id", "language", "spot", "guess", "spot_table"]
        let placer = try id(row, "placer_user_id")
        let guesser = try id(row, "guesser_user_id")
        let sealed = ["sealed_topic", "sealed_guess", "sealed_spot"]
        guard placer != guesser, [placer, guesser].contains(requester.encryptionID),
              sealed.allSatisfy({ row[$0] == nil || row[$0] is String }),
              row["sealed_spot"] == nil || placer == requester.encryptionID || row["sealed_guess"] != nil,
              hidden.allSatisfy({ row[$0] == nil }) else { throw DataExportServiceError.integrity }
        let round = try id(row, "id")
        if let wire = row.removeValue(forKey: "sealed_topic") as? String {
            try author(of: wire, is: placer)
            let field = try Field("consensio_topic", round, id(row, "content_revision"), shared: true)
            if let topic = try object(wire, field: field, row: row, as: "topic", missing: missing) {
                for name in ["subject", "left_end", "right_end", "topic_id", "language"] {
                    row[name] = topic[name] as? String
                }
            }
        }
        var guessGap: DataExportGap.Reason?
        if let wire = row.removeValue(forKey: "sealed_guess") as? String {
            guard row["guessed_at"] is String else { throw DataExportServiceError.integrity }
            try author(of: wire, is: guesser)
            let field = try Field("consensio_guess", round, id(row, "guess_revision"), shared: true)
            let bytes = try open(wire, field: field, row: row, as: "guess") {
                guessGap = $0.reason
                missing($0)
            }
            row["guess"] = try position(bytes)
        }
        if let wire = row.removeValue(forKey: "sealed_spot") as? String {
            let bytes = try spot(wire, row: row, placer: placer, guessGap: guessGap, missing: missing)
            row["spot"] = try position(bytes)
        }
        try checkScore(row)
        row["content_revision"] = nil
        row["guess_revision"] = nil
    }

    private func position(_ bytes: Data?) throws -> Int? {
        guard let bytes else { return nil }
        guard bytes.count == 3, bytes.allSatisfy({ (48...57).contains($0) }),
              let text = String(data: bytes, encoding: .utf8),
              let value = Int(text), (0...ConsensioRules.maxSpot).contains(value) else {
            throw DataExportServiceError.integrity
        }
        return value
    }

    private func checkScore(_ row: Row) throws {
        guard let spot = row["spot"] as? Int, let guess = row["guess"] as? Int else { return }
        let difference = abs(spot - guess)
        guard row["distance"] as? Int == difference,
              row["points"] as? Int == ConsensioRules.points(distance: difference) else {
            throw DataExportServiceError.integrity
        }
    }

    /// Another player's gated spot is released only after this requester signed a guess for the same
    /// round. It needs the active relationship key. The personal export key opens only one's own spot.
    private func spot(
        _ wire: String, row: Row, placer: String, guessGap: DataExportGap.Reason?, missing: Missing
    ) throws -> Data? {
        let round = try id(row, "id")
        let revision = try id(row, "content_revision")
        if placer == requester.encryptionID {
            let field = Field("consensio_spot", round, revision, audience: .gated)
            return try open(wire, field: field, row: row, as: "spot", missing: missing)
        }
        guard row["guessed_at"] is String, row["guess_revision"] != nil,
              let author = UUID(uuidString: placer) else { throw DataExportServiceError.integrity }
        let field = ContentBinding("consensio_spot", object: round, revision: revision, audience: .gated)
        let header = try encryption.inspect(wire)
        let couple = try id(row, "couple_id")
        guard header.author == author, header.binding == field, header.couple?.encryptionID == couple else {
            throw DataExportServiceError.integrity
        }
        guard row["guess"] is Int else {
            missing(DataExportGap(field: "spot", reason: guessGap ?? .missingKey))
            return nil
        }
        return try DataExportGap.open("spot", missing: missing) {
            let identity = try encryption.requireIdentity()
            guard identity.userID == requester else { throw DataExportServiceError.integrity }
            if identity.partnerID == nil, identity.coupleID == nil { throw ContentProtectionError.missingKey }
            guard identity.partnerID == author, couple == identity.coupleID?.encryptionID else {
                throw DataExportServiceError.integrity
            }
            return try encryption.open(wire, for: field, author: author)
        }
    }
}
