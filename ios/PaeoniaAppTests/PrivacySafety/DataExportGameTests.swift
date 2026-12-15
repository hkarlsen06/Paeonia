import Foundation
import Testing
@testable import PaeoniaApp

nonisolated struct DataExportGameTests {
    typealias Row = DataExportFixture.Row

    @Test func unfinishedWordAndPrivateGuessAreNotExportedForTheOtherPlayer() throws {
        let fixture = DataExportFixture()
        let reader = try fixture.reader(workspace: DataExportWorkspace())
        let bob = PaeoniaEncryption()
        bob.install(fixture.pair.session(for: fixture.pair.bob))
        let round = UUID().encryptionID
        let item = UUID().encryptionID
        let word = ContentBinding("draw_guess_word", object: round, revision: round)
        let guess = ContentBinding("draw_guess_guess", object: round, revision: item)
        func padded(_ value: String) -> Data {
            Data(value.utf8) + Data(repeating: 0x20, count: 160 - value.utf8.count)
        }
        var row: Row = [
            "id": round, "couple_id": fixture.pair.couple.encryptionID,
            "drawer_user_id": fixture.pair.bob.id.encryptionID,
            "state": "guessing", "sealed_word": try bob.sealEphemeral(padded("blå hval"), for: word)
        ]
        #expect(throws: DataExportServiceError.integrity) {
            try reader.readable(row, table: "game_moves") { _ in }
        }
        row["state"] = "missed"
        let result = try reader.readable(row, table: "game_moves") { _ in Issue.record("Missing answer") }
        #expect(result["word"] as? String == "blå hval")
        #expect(result["sealed_word"] == nil)
        var own: Row = [
            "id": item, "move_id": round, "user_id": fixture.userID, "couple_id": fixture.pair.couple.encryptionID,
            "sealed_text": try fixture.encryption.sealEphemeral(padded("panda"), for: guess)
        ]
        let entry = try reader.readable(own, table: "game_guesses") { _ in Issue.record("Missing guess") }
        #expect(entry["text"] as? String == "panda")
        own["user_id"] = fixture.pair.bob.id.encryptionID
        #expect(throws: DataExportServiceError.integrity) {
            try reader.readable(own, table: "game_guesses") { _ in }
        }
    }

    @Test func privateAndSharedBoardMarksKeepTheOriginalDrawingBytes() throws {
        let fixture = DataExportFixture()
        let reader = try fixture.reader(workspace: DataExportWorkspace())
        let bytes = Data([0, 128, 0, 255])
        for audience in [ContentAudience.personal, .shared] {
            let revision = UUID().encryptionID
            let field = ContentBinding("board_mark", object: fixture.userID, revision: revision, audience: audience)
            let row: Row = [
                "couple_id": fixture.pair.couple.encryptionID, "user_id": fixture.userID,
                "drawing_revision": revision, "drawing": try fixture.encryption.sealEphemeral(bytes, for: field)
            ]
            let result = try reader.readable(row, table: "board_game_marks") { _ in Issue.record("Missing drawing") }
            #expect(result["drawing"] as? String == bytes.base64EncodedString())
            #expect(result["drawing_revision"] == nil)
        }
    }

    @Test func boardHistoryAndPreviousStakeCannotBeReplayedIntoANewRound() throws {
        let fixture = DataExportFixture()
        let reader = try fixture.reader(workspace: DataExportWorkspace())
        let board = UUID().encryptionID
        let revision = fixture.revision.encryptionID
        let binding = ContentBinding("board_stake", object: board + ":4", revision: revision)
        let previous: Row = [
            "first_user_id": fixture.userID, "game_number": 4, "stake_revision": revision,
            "stake": try fixture.encryption.sealEphemeral(Data(fixture.marker.utf8), for: binding)
        ]
        let current: Row = [
            "id": board, "couple_id": fixture.pair.couple.encryptionID, "first_user_id": fixture.userID,
            "game_number": 5, "previous": previous
        ]
        let result = try reader.readable(current, table: "board_games") { _ in Issue.record("Missing stake") }
        #expect((result["previous"] as? Row)?["stake"] as? String == fixture.marker)
        var history = previous
        history["game_id"] = board
        history["couple_id"] = fixture.pair.couple.encryptionID
        let entry = try reader.readable(history, table: "board_game_history") { _ in Issue.record("Missing stake") }
        #expect(entry["stake"] as? String == fixture.marker)
        history["game_number"] = 5
        #expect(throws: DataExportServiceError.integrity) {
            try reader.readable(history, table: "board_game_history") { _ in }
        }
        history["stake"] = nil
        history["game_id"] = nil
        let older = try reader.readable(history, table: "board_game_history") { _ in Issue.record("No stake to open") }
        #expect(older["stake_revision"] == nil)
    }
}
