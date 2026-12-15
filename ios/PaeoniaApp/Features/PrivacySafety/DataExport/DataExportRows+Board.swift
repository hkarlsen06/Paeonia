import Foundation

nonisolated extension DataExportRows {
    func readBoard(_ table: String, row: inout Row, missing: Missing) throws {
        if table == "board_game_marks" {
            try readMark(row: &row, missing: missing)
            return
        }
        // A legacy history row without a protected stake has no game_id.
        if table == "board_game_history", row["stake"] == nil {
            row["stake_revision"] = nil
            return
        }
        let board = try id(row, table == "board_games" ? "id" : "game_id")
        try readStake(board: board, row: &row, missing: missing)
        if var previous = row["previous"] as? Row {
            previous["couple_id"] = row["couple_id"]
            try readStake(board: board, row: &previous) {
                missing(DataExportGap(field: "previous." + $0.field, reason: $0.reason))
            }
            previous["couple_id"] = nil
            row["previous"] = previous
        }
    }

    private func readStake(board: String, row: inout Row, missing: Missing) throws {
        guard row["photo_media_asset_id"] == nil else { throw DataExportServiceError.integrity }
        defer { row["stake_revision"] = nil }
        guard let wire = row["stake"] as? String else { return }
        let starter = try id(row, "first_user_id")
        try author(of: wire, is: starter)
        if row["stake_by_user_id"] != nil {
            guard try id(row, "stake_by_user_id") == starter else { throw DataExportServiceError.integrity }
        }
        guard let number = row["game_number"] as? Int else { throw DataExportServiceError.integrity }
        let field = try Field("board_stake", "\(board):\(number)", id(row, "stake_revision"), shared: true)
        try text("stake", field, row: &row, missing: missing)
    }

    private func readMark(row: inout Row, missing: Missing) throws {
        try own(row, "user_id")
        defer { row["drawing_revision"] = nil }
        guard let wire = row.removeValue(forKey: "drawing") as? String else { return }
        let audience = try encryption.inspect(wire).binding.audience
        guard audience == .personal || audience == .shared else { throw DataExportServiceError.integrity }
        let field = try Field("board_mark", id(row, "user_id"), id(row, "drawing_revision"), audience: audience)
        guard let bytes = try open(wire, field: field, row: row, as: "drawing", missing: missing) else { return }
        row["drawing"] = bytes.base64EncodedString()
    }
}
