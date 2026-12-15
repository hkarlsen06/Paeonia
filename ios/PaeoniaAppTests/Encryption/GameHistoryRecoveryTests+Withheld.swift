import Foundation
import Testing
@testable import PaeoniaApp

nonisolated extension GameHistoryRecoveryTests {
    func hiddenDrawing(_ reset: Reset, history: Bool = true, number: Int = 8) -> Row {
        [
            "id": UUID().encryptionID, "drawer_user_id": reset.pair.alice.id.encryptionID,
            "guesser_user_id": reset.pair.bob.id.encryptionID, "word": NSNull(), "round_number": number,
            "state": "missed", "drawing_accessibility_text": NSNull(), "drawing_media_asset_id": NSNull(),
            history ? "guesses" : "attempts": [Row](), "legacy_withheld": true,
        ]
    }

    @Test func withheldDrawingKeepsPagingAndNewResultsButCannotHideAnyRemainingContent() throws {
        let reset = Reset()
        let old = hiddenDrawing(reset)
        let fresh = try drawing(reset.reader, word: "tea")
        let page: Row = ["rounds": [old, fresh], "next_before_round_number": 8]
        for live in [false, true] {
            let result = try #require(open(drawings, page, reset.reader, live: live) as? Row)
            #expect((result["rounds"] as? [Row])?.compactMap { $0["word"] as? String } == ["tea"])
            #expect(result["next_before_round_number"] as? Int == 8)
        }
        for (key, value) in [
            "sealed_word": try #require(fresh["sealed_word"]), "guesses": ["private"],
            "drawing_accessibility_text": "private", "drawing_media_asset_id": UUID().encryptionID,
            "guesser_user_id": UUID().encryptionID, "state": "guessing", "other_field": "private",
            "points": ["sealed_word": "private"],
        ] as Row {
            var invalid = old
            invalid[key] = value
            #expect(throws: ContentProtectionError.self) { try open(drawings, ["rounds": [invalid]], reset.reader) }
        }
        for invalidFlag: Any in [1, "true", false, NSNull()] as [Any] {
            var invalid = old
            invalid["legacy_withheld"] = invalidFlag
            #expect(throws: ContentProtectionError.wrongContext) {
                try open(drawings, ["rounds": [invalid]], reset.reader)
            }
        }
    }
}

nonisolated extension GameHistoryRecoveryTests {
    @Test func withheldDrawingCannotCreateANewTurnOrCrossCouples() throws {
        let reset = Reset()
        let path = "drawAndGuess:get_draw_and_guess"
        let hidden = hiddenDrawing(reset, history: false)
        var screen = reset.screen
        screen["current_round"] = hidden
        screen["recent_rounds"] = [hidden]
        let shown = try #require(open(path, screen, reset.reader, live: true) as? Row)
        #expect(shown["current_round"] is NSNull && (shown["recent_rounds"] as? [Row])?.isEmpty == true)
        let round = hiddenDrawing(reset)
        let envelope: Row = ["kind": "draw_and_guess", "guesses": [String](), "result": round]
        #expect(try open(chat, envelope, reset.reader) is NSNull)
        #expect(try open("drawAndGuess:get_draw_and_guess_history_round", round, reset.reader) is NSNull)
        screen["current_round"] = hidden.merging(["state": "drawing"]) { _, new in new }
        #expect(throws: ContentProtectionError.wrongContext) { try open(path, screen, reset.reader) }
        screen["current_round"] = hidden
        screen["couple_id"] = UUID().encryptionID
        #expect(throws: ContentProtectionError.wrongContext) { try open(path, screen, reset.reader) }
        let closed = PaeoniaEncryption.inMemory()
        #expect(throws: ContentProtectionError.locked) { try open(drawings, ["rounds": [round]], closed) }
    }

    @Test func gameFavoritesKeepTheStarAndUseOnlyALocalUnavailableFlag() throws {
        let reset = Reset()
        let summary: Row = [
            "title": NSNull(), "number": 2, "occurred_at": "2026-12-14T00:00:00Z",
            "answer_text": NSNull(), "bounds": NSNull(), "legacy_withheld": true,
        ]
        let starred: [Row] = ["game_round", "story_chain_story", "corpse_figure"].map {
            ["kind": $0, "target_id": UUID().encryptionID, "summary": summary]
        }
        let output = try #require(open(favorites, starred, reset.reader, live: true) as? [Row])
        #expect(output.compactMap { $0["target_id"] as? String } == starred.compactMap { $0["target_id"] as? String })
        let previews = output.compactMap { $0["summary"] as? Row }
        #expect(previews.count == 3)
        #expect(previews.allSatisfy { $0["unreadable"] as? Bool == true && $0["legacy_withheld"] == nil })
        for item in starred {
            for field in ["title", "sealed_title", "title_revision", "title_author", "title_round_id", "answer_text"] {
                var invalid = item
                invalid["summary"] = summary.merging([field: "private"]) { _, new in new }
                #expect(throws: ContentProtectionError.wrongContext) { try open(favorites, [invalid], reset.reader) }
            }
        }
    }

    @Test func legacyBoardFieldsAndDrawingRecordUsePlainNullWhileTheScoresSurvive() throws {
        let reset = Reset()
        let row: Row = ["game_number": 8, "stake": NSNull(), "stake_revision": NSNull(), "moves": [1, 4, 9]]
        let path = "boardGames:get_board_game_history"
        let result = try #require(open(path, ["games": [row]], reset.reader) as? Row)
        #expect((result["games"] as? [Row])?.first?["moves"] as? [Int] == [1, 4, 9])
        var board = reset.screen
        board["mine"] = NSNull()
        board["partner"] = NSNull()
        let empty = try #require(open("boardGames:get_board_game_marks", board, reset.reader) as? Row)
        #expect(empty["mine"] is NSNull && empty["partner"] is NSNull)
        let stats: Row = ["fastest_solve_word": NSNull(), "solves": 5]
        let records = try #require(open("drawAndGuess:get_draw_and_guess_records", ["partners": [stats]],
                                        reset.reader) as? Row)
        #expect((records["partners"] as? [Row])?.first?["solves"] as? Int == 5)
    }

    @Test func aWithheldReadCannotStandInForAMoveOrNameReceipt() throws {
        let reset = Reset()
        let word = try drawing(reset.reader, word: "tea")
        let pick: Row = ["word": NSNull(), "legacy_withheld": true, "round_id": try #require(word["id"]),
                         "sealed_word": try #require(word["sealed_word"])]
        #expect(throws: ContentProtectionError.wrongContext) {
            try open("drawAndGuess:pick_draw_word", pick, reset.reader)
        }
        let story = try CreationGameProtectionTests().finishedStory(reset.reader)
        let title: Row = ["story_id": try #require(story["id"]), "title": try #require(story["title"]),
                          "title_revision": try #require(story["title_revision"]), "legacy_withheld": true,
                          "titled_by_user_id": reset.pair.alice.id.encryptionID]
        #expect(throws: ContentProtectionError.wrongContext) {
            try open("storyChain:name_story", title, reset.reader)
        }
        let seen: Row = ["figure_id": UUID().encryptionID, "legacy_withheld": true, "name": NSNull(),
                         "reveal_seen_at": "2026-12-14T05:00:00Z"]
        #expect(throws: ContentProtectionError.wrongContext) {
            try open("exquisiteCorpse:mark_exquisite_corpse_reveal_seen", seen, reset.reader)
        }
    }

    @Test func withheldStoryStillChecksEveryLineAndHistoryPreview() throws {
        let reset = Reset()
        let fixtures = CreationGameProtectionTests()
        let fresh = try fixtures.finishedStory(reset.partner)
        let owner = reset.pair.alice.id.encryptionID
        let line: Row = ["id": UUID().encryptionID, "number": 1, "author_user_id": owner,
                         "text": NSNull(), "dare_word": NSNull()]
        var hidden: Row = ["id": UUID().encryptionID, "state": "finished", "starter_user_id": owner,
                           "title": NSNull(), "lines": [line], "opening_id": NSNull(),
                           "opening_text": NSNull(), "legacy_withheld": true]
        var screen = reset.screen
        screen["previous_story"] = hidden
        screen["current_story"] = fresh
        let state = try #require(open("storyChain:get_story_chain", screen, reset.reader, live: true) as? Row)
        #expect(state["previous_story"] is NSNull && (state["current_story"] as? Row)?["title"] as? String == "Snow")
        #expect(try open(chat, ["kind": "story_chain", "result": hidden], reset.reader) is NSNull)
        let item: Row = ["id": UUID().encryptionID, "title": NSNull(), "first_line": NSNull(),
                         "legacy_withheld": true, "story_number": 7]
        let page: Row = ["next_before_story_number": 7, "stories": [item, try fixtures.summary(fresh)]]
        let path = "storyChain:get_story_chain_history"
        let history = try #require(open(path, page, reset.reader) as? Row)
        #expect(history["next_before_story_number"] as? Int == 7)
        #expect((history["stories"] as? [Row])?.compactMap { $0["first_line"] as? String } == ["It started in winter."])
        let bad = item.merging(["first_line": "private"]) { _, new in new }
        #expect(throws: ContentProtectionError.wrongContext) { try open(path, ["stories": [bad]], reset.reader) }
        let detail = "storyChain:get_story_chain_story"
        hidden["state"] = "writing"
        #expect(throws: ContentProtectionError.wrongContext) { try open(detail, hidden, reset.reader) }
        hidden["state"] = "finished"
        for key in ["text", "revision", "dare_word", "author_user_id"] {
            hidden["lines"] = [line.merging([key: UUID().encryptionID]) { _, new in new }]
            #expect(throws: ContentProtectionError.wrongContext) { try open(detail, hidden, reset.reader) }
        }
    }

    @Test func withheldCreatureKeepsNextPageAndVerifiesTheWholeFoldedDrawing() throws {
        let reset = Reset()
        let fixtures = CreationGameProtectionTests()
        let fresh = try fixtures.creature(reset.partner)
        var hidden = try fixtures.creature(reset.reader)
        var parts = try #require(hidden["parts"] as? [Row])
        parts[0]["drawing_accessibility_text"] = NSNull()
        hidden["parts"] = parts
        hidden["name"] = NSNull()
        hidden["legacy_withheld"] = true
        let page: Row = ["figures": [hidden, fresh], "next_before_figure_number": 30]
        let path = "exquisiteCorpse:get_exquisite_corpse_history"
        let history = try #require(open(path, page, reset.reader) as? Row)
        #expect(history["next_before_figure_number"] as? Int == 30)
        let figures = try #require(history["figures"] as? [Row])
        #expect(figures.count == 1 && (figures.first?["id"] as? String) == fresh["id"] as? String)
        #expect(try open(chat, ["kind": "exquisite_corpse", "result": hidden], reset.reader) is NSNull)
        var screen = reset.screen
        screen["recent_figures"] = [hidden, fresh]
        let live = "exquisiteCorpse:get_exquisite_corpse"
        let state = try #require(open(live, screen, reset.reader, live: true) as? Row)
        #expect((state["recent_figures"] as? [Row])?.count == 1)
        let wronglyNamed = hidden.merging(["named_by_user_id": reset.pair.alice.id.encryptionID]) { _, new in new }
        #expect(throws: ContentProtectionError.wrongContext) {
            try open(path, ["figures": [wronglyNamed]], reset.reader)
        }
        for key in ["idea", "idea_revision", "drawing_media_asset_id", "strip_media_asset_id",
                    "drawing_accessibility_text", "drawer_user_id"] {
            var damaged = parts
            damaged[3][key] = UUID().encryptionID
            hidden["parts"] = damaged
            #expect(throws: ContentProtectionError.wrongContext) { try open(path, ["figures": [hidden]], reset.reader) }
        }
        hidden["finished_at"] = NSNull()
        hidden["parts"] = Array(parts.prefix(3))
        screen["current_figure"] = hidden
        #expect(throws: ContentProtectionError.wrongContext) { try open(live, screen, reset.reader) }
    }
}
