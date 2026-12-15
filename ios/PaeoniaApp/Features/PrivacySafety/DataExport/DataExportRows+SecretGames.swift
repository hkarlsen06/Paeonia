import Foundation

nonisolated extension DataExportRows {
    func readSecretGame(_ table: String, row: inout Row, missing: Missing) throws {
        switch table {
        case "piccante_games", "piccante_results":
            try readBox(row: &row, history: table == "piccante_results", missing: missing)
        case "piccante_retired_hides":
            try readInterruptedHide(row: &row, missing: missing)
        case "guess_my_spot_rounds":
            try readSpotPhoto(row: &row, missing: missing)
        default:
            throw DataExportServiceError.integrity
        }
    }

    private func readBox(row: inout Row, history: Bool, missing: Missing) throws {
        guard var state = row["state"] as? Row, state["pending_bite"] == nil,
              let number = state["game_number"] as? Int, number > 0,
              !history || row["game_number"] as? Int == number,
              let chilis = state["chilis"] as? [Row], chilis.count <= 1,
              let sniffs = state["sniffs"] as? [Row] else { throw DataExportServiceError.integrity }
        for sniff in sniffs {
            try own(sniff, "user_id")
            guard sniff["has_chili"] == nil else { throw DataExportServiceError.integrity }
        }
        let object = try id(row, history ? "game_id" : "id") + ":" + String(number)
        state["chilis"] = try chilis.map { chili in
            try own(chili, "user_id")
            guard let sealed = chili["sealed"] as? Row, sealed["openings"] == nil, sealed["commitments"] == nil,
                  let size = state["size"] as? Int, (3...5).contains(size) else {
                throw DataExportServiceError.integrity
            }
            return try readChili(sealed, object: object, size: size, row: row, missing: missing)
        }
        state["sealed"] = nil
        row["state"] = state
    }

    /// A legacy choice was sealed for its author at import. An interrupted encrypted game keeps
    /// the two original author wraps. Neither path includes the tile commitments or their salts.
    private func readInterruptedHide(row: inout Row, missing: Missing) throws {
        try own(row, "user_id")
        guard let number = row["game_number"] as? Int, number > 0,
              let size = row["size"] as? Int, (3...5).contains(size),
              row["tile"] == nil, row["note"] == nil else { throw DataExportServiceError.integrity }
        let key = try id(row, "game_id") + ":" + String(number)
        if let choice = row.removeValue(forKey: "sealed_choice") {
            let field = try Field("piccante_interrupted", key, id(row, "revision"), audience: .personal)
            guard row["sealed_chili"] == nil, row["sealed_note"] == nil else { throw DataExportServiceError.integrity }
            guard let item = try object(choice, field: field, row: row, as: "choice", missing: missing) else { return }
            guard let tile = item["tile"] as? Int, (0..<(size * size)).contains(tile),
                  item["note"] == nil || item["note"] is String else { throw DataExportServiceError.integrity }
            row["tile"] = tile
            row["note"] = item["note"]
        } else if row["revision"] != nil {
            guard let chili = row.removeValue(forKey: "sealed_chili"),
                  let note = row.removeValue(forKey: "sealed_note") else { throw DataExportServiceError.integrity }
            let fields: Row = ["revision": try id(row, "revision"), "chili": chili, "note": note]
            let item = try readChili(fields, object: key, size: size, row: row, missing: missing)
            row["tile"] = item["tile"]
            row["note"] = item["note"]
        }
    }

    private func readChili(
        _ sealed: Row, object: String, size: Int, row: Row, missing: Missing
    ) throws -> Row {
        var value: Row = ["user_id": requester.encryptionID]
        let revision = try id(sealed, "revision")
        let tile = Field("piccante_chili", object, revision, audience: .gated)
        let note = Field("piccante_note", object, revision, audience: .gated)
        if let bytes = try open(sealed["chili"], field: tile, row: row, as: "state.chilis.tile", missing: missing) {
            guard bytes.count == 17, let index = bytes.first, Int(index) < size * size else {
                throw DataExportServiceError.integrity
            }
            value["tile"] = Int(index)
        }
        if let data = try open(sealed["note"], field: note, row: row, as: "state.chilis.note", missing: missing) {
            guard data.count == 240, let text = String(data: data, encoding: .utf8) else {
                throw DataExportServiceError.integrity
            }
            value["note"] = text
            trimPadding("note", row: &value)
            if (value["note"] as? String)?.isEmpty == true { value["note"] = nil }
        }
        return value
    }

    private func readSpotPhoto(row: inout Row, missing: Missing) throws {
        let round = try id(row, "id")
        let sender = try id(row, "sender_user_id")
        let guesser = try id(row, "guesser_user_id")
        let place = ["place_name", "place_city", "place_country_code", "taken_on"]
        let plain = place + ["spot_latitude", "spot_longitude", "guess_latitude", "guess_longitude"]
        guard sender != guesser, [sender, guesser].contains(requester.encryptionID),
              plain.allSatisfy({ row[$0] == nil }) else { throw DataExportServiceError.integrity }
        if sender != requester.encryptionID {
            let hidden = ["photo_media_asset_id", "photo_width", "photo_height", "sealed_spot", "spot_revision"]
            guard hidden.allSatisfy({ row[$0] == nil }) else { throw DataExportServiceError.integrity }
        }
        if let wire = row.removeValue(forKey: "sealed_spot") {
            let field = try Field("guess_spot", round, id(row, "spot_revision"), audience: .gated)
            if let spot = try object(wire, field: field, row: row, as: "spot", missing: missing) {
                row["spot_latitude"] = spot["latitude"]
                row["spot_longitude"] = spot["longitude"]
                for name in place { row[name] = spot[name] }
            }
        }
        try readSpotPin(round, guesser: guesser, row: &row, missing: missing)
        row["spot_revision"] = nil
        row["guess_revision"] = nil
    }

    private func readSpotPin(_ round: String, guesser: String, row: inout Row, missing: Missing) throws {
        if let wire = row.removeValue(forKey: "sealed_guess") as? String {
            guard row["guessed_at"] is String else { throw DataExportServiceError.integrity }
            try author(of: wire, is: guesser)
            let field = try Field("guess_spot_guess", round, id(row, "guess_revision"), shared: true)
            if let guess = try object(wire, field: field, row: row, as: "guess", missing: missing) {
                row["guess_latitude"] = guess["latitude"]
                row["guess_longitude"] = guess["longitude"]
            }
        }
    }
}
