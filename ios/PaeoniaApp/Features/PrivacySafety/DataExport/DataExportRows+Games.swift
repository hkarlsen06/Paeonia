import Foundation

nonisolated extension DataExportRows {
    func readGames(_ table: String, row: inout Row, missing: Missing) throws {
        switch table {
        case "story_chain_stories", "exquisite_corpse_parts", "exquisite_corpse_figures":
            try readCreation(table, row: &row, missing: missing)
        case "board_games", "board_game_history", "board_game_marks":
            try readBoard(table, row: &row, missing: missing)
        case "mind_meld_words", "consensio_games", "consensio_rounds":
            try readWordGame(table, row: &row, missing: missing)
        case "guess_my_spot_rounds", "piccante_games", "piccante_results", "piccante_retired_hides":
            try readSecretGame(table, row: &row, missing: missing)
        case "games", "game_moves", "game_guesses":
            try readDrawGame(table, row: &row, missing: missing)
        default:
            break
        }
    }

    private func readDrawGame(_ table: String, row: inout Row, missing: Missing) throws {
        switch table {
        case "games":
            guard row["word_histories"] == nil, row["word_choices"] == nil else {
                throw DataExportServiceError.integrity
            }
        case "game_moves":
            try readWord(row: &row, missing: missing)
        case "game_guesses":
            try readGuess(row: &row, missing: missing)
        default:
            break
        }
    }

    private func readWord(row: inout Row, missing: Missing) throws {
        guard row["word_tag"] == nil, row["word"] == nil, row["word_id"] == nil else {
            throw DataExportServiceError.integrity
        }
        guard let value = row.removeValue(forKey: "sealed_word") as? String else { return }
        let drawer = try id(row, "drawer_user_id")
        let finished = row["state"] as? String == "solved" || row["state"] as? String == "missed"
        guard finished || drawer == requester.encryptionID else { throw DataExportServiceError.integrity }
        try author(of: value, is: drawer)
        let item = try id(row, "id")
        row["word"] = value
        try text("word", Field("draw_guess_word", item, item, shared: true), row: &row, missing: missing)
        trimPadding("word", row: &row)
    }

    private func readGuess(row: inout Row, missing: Missing) throws {
        try own(row, "user_id")
        guard row["text"] == nil else { throw DataExportServiceError.integrity }
        guard let value = row.removeValue(forKey: "sealed_text") else { return }
        let field = try Field("draw_guess_guess", id(row, "move_id"), id(row, "id"))
        row["text"] = value
        try text("text", field, row: &row, missing: missing)
        trimPadding("text", row: &row)
    }
}
