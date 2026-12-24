import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct CreationGameProtectionTests {
    typealias Row = [String: Any]
    typealias Route = CreationGameProtection.Route

    private func request(_ route: Route, _ input: Row, _ device: PaeoniaEncryption) throws -> Row {
        let data = try JSONSerialization.data(withJSONObject: ["path": route.rawValue, "args": input])
        let wire = try ContentWire.request(data, path: route.rawValue, encryption: device)
        let body = try #require(JSONSerialization.jsonObject(with: wire) as? Row)
        return try #require(body["args"] as? Row)
    }

    private func opened(_ route: Route, _ input: Row, _ device: PaeoniaEncryption) throws -> Row {
        if route == .storyState || route == .figureState {
            let data = try JSONSerialization.data(withJSONObject: input)
            let live = try ContentWire.live(data, path: route.rawValue, encryption: device)
            return try #require(JSONSerialization.jsonObject(with: live) as? Row)
        }
        let data = try JSONSerialization.data(withJSONObject: ["status": "success", "value": input])
        let plain = try ContentWire.response(data, path: route.rawValue, encryption: device)
        let result = try #require(JSONSerialization.jsonObject(with: plain) as? Row)
        return try #require(result["value"] as? Row)
    }

    private func screen(_ device: PaeoniaEncryption) throws -> Row {
        let identity = try device.requireIdentity()
        return [
            "user_id": identity.userID.uuidString, "partner_user_id": try #require(identity.partnerID).uuidString,
            "couple_id": try #require(identity.coupleID).uuidString,
        ]
    }

    private func sealedLine(_ device: PaeoniaEncryption, story: UUID) throws -> Row {
        let line = UUID()
        let revision = UUID()
        let input: Row = [
            "p_story_id": story.uuidString, "p_line_id": line.uuidString, "p_client_operation_id": revision.uuidString,
            "p_text": "En hemmelig setning", "p_dare_word": "høst", "p_dare_word_id": "host_word",
        ]
        let first = try request(.line, input, device)
        let retry = try request(.line, input, device)
        for key in ["p_text", "p_dare_word", "p_dare_word_id", "p_choice_tag"] {
            let value = try #require(first[key] as? String)
            #expect(value == retry[key] as? String)
            #expect(value != input[key] as? String)
        }
        return [
            "id": line.uuidString, "revision": revision.uuidString, "number": 1,
            "author_user_id": try device.requireIdentity().userID.uuidString,
            "text": try #require(first["p_text"]), "dare_word": try #require(first["p_dare_word"]),
        ]
    }

    @Test func protectedStoryLinesRejectTamperAndWrongContext() throws {
        let pair = try EncryptionFixture.makePair()
        let storyID = UUID()
        let line = try sealedLine(pair.alice, story: storyID)
        var story: Row = [
            "id": storyID.uuidString, "starter_user_id": try pair.alice.requireIdentity().userID.uuidString,
            "lines": [line],
        ]
        let result = try opened(.story, story, pair.bob)
        let first = try #require((result["lines"] as? [Row])?.first)
        #expect(first["text"] as? String == "En hemmelig setning")
        #expect(first["dare_word"] as? String == "høst")
        let untrusted = try EncryptionFixture.makePair()
        #expect(throws: (any Error).self) { try opened(.story, story, untrusted.alice) }
        for key in ["author_user_id", "revision", "id", "text", "dare_word"] {
            var changed = line
            changed[key] = UUID().uuidString
            story["lines"] = [changed]
            #expect(throws: (any Error).self) { try opened(.story, story, pair.bob) }
        }
        story["lines"] = [line]
        story["id"] = UUID().uuidString
        #expect(throws: (any Error).self) { try opened(.story, story, pair.bob) }
        pair.alice.lock()
        #expect(throws: ContentProtectionError.locked) { try sealedLine(pair.alice, story: storyID) }
    }

    @Test func sealedTextUsesTheSameWhitespaceAndScalarLimitsAsTheComposer() throws {
        let pair = try EncryptionFixture.makePair()
        let sender = try pair.alice.requireIdentity().userID
        let story = UUID().encryptionID
        let revision = UUID().encryptionID
        let sent = CreationGameProtection.Item(object: story, revision: revision, encryption: pair.alice)
        let received = CreationGameProtection.Item(object: story, revision: revision, encryption: pair.bob)
        let title = "\u{85}" + String(repeating: "🌙", count: 39)
        let wire = try sent.seal(title, as: .title)
        #expect(try received.open(wire, as: .title, author: sender) == title)
        for invalid in [title + "!", "\u{FEFF}A", " A", "A "] {
            #expect(throws: ContentProtectionError.malformed) { try sent.seal(invalid, as: .title) }
        }
        let longest = String(repeating: "🌙", count: 240)
        _ = try sent.seal(longest, as: .line)
        #expect(throws: ContentProtectionError.malformed) { try sent.seal(longest + "!", as: .line) }
    }

    @Test func choicesArePaddedAndUsedEntriesAreSkippedUntilTheDeckResets() throws {
        let pair = try EncryptionFixture.makePair()
        let choices = ["snø", "savannen", "trær", "katten"].map { ["opening_id": $0, "text": $0 + "."] }
        let selected = try choices.map { entry in
            try request(.start, [
                "p_story_id": UUID().uuidString, "p_client_operation_id": UUID().uuidString,
                "p_opening_id": try #require(entry["opening_id"]), "p_opening_text": try #require(entry["text"]),
            ], pair.alice)
        }
        for key in ["p_opening_id", "p_opening_text"] {
            let lengths = try selected.map { try #require($0[key] as? String).utf8.count }
            #expect(Set(lengths).count == 1)
        }
        var state = try screen(pair.bob)
        let turn = try pair.bob.requireIdentity().userID.uuidString
        state["game"] = ["id": UUID().uuidString, "turn_number": 1, "turn_user_id": turn]
        state["choice_language"] = "nb"
        state["opening_choices"] = choices
        let tags = try selected.map { try #require($0["p_choice_tag"] as? String) }
        state["used_choice_tags"] = [tags[0]]
        let filtered = try opened(.storyState, state, pair.bob)
        let shown = try #require(filtered["opening_choices"] as? [Row])
        #expect(Set(shown.compactMap { $0["opening_id"] as? String }) == ["savannen", "trær", "katten"])
        #expect(shown.allSatisfy { $0["language"] as? String == "nb" })
        state["used_choice_tags"] = tags
        let reset = try opened(.storyState, state, pair.bob)
        let restarted = try #require(reset["opening_choices"] as? [Row])
        state["used_choice_tags"] = [String]()
        let fresh = try opened(.storyState, state, pair.bob)
        let initial = try #require(fresh["opening_choices"] as? [Row])
        #expect(restarted.count == 3)
        #expect(restarted.map { $0["opening_id"] as? String } == initial.map { $0["opening_id"] as? String })
        let partnerState = try state.merging(screen(pair.alice)) { _, fresh in fresh }
        #expect(throws: ContentProtectionError.wrongContext) { try opened(.storyState, partnerState, pair.alice) }
    }

    @Test func onlyTheDrawerDealsIdeasAndTheOrderIsStableAcrossReads() throws {
        let pair = try EncryptionFixture.makePair()
        let user = try pair.alice.requireIdentity().userID.uuidString
        let game: Row = ["id": UUID().uuidString, "turn_user_id": user, "figure_number": 1, "part_index": 0]
        let pool = (1...50).map { ["id": "head-\($0)", "text": "Idea \($0)"] }
        var state = try screen(pair.alice)
        state["game"] = game
        state["recent_figures"] = [Row]()
        state["ideas"] = pool
        let first = try opened(.figureState, state, pair.alice)
        let ideas = try #require(first["ideas"] as? [[String: String]])
        #expect(Set(ideas.compactMap { $0["id"] }).count == 12)
        state["ideas"] = Array(pool.reversed())
        let repeatRead = try opened(.figureState, state, pair.alice)
        #expect(repeatRead["ideas"] as? [[String: String]] == ideas)
        let partnerState = try state.merging(screen(pair.bob)) { _, fresh in fresh }
        #expect(throws: ContentProtectionError.wrongContext) { try opened(.figureState, partnerState, pair.bob) }
    }

    @Test func storyHistoryOpensBothKindsOfFirstLine() throws {
        let pair = try EncryptionFixture.makePair()
        let author = try pair.alice.requireIdentity().userID.uuidString
        let story = UUID()
        let line = try sealedLine(pair.alice, story: story)
        let revision = UUID().uuidString
        let title = try request(.title, [
            "p_story_id": story.uuidString, "p_client_operation_id": revision, "p_title": "Historien",
        ], pair.alice)
        var item: Row = [
            "id": story.uuidString, "first_line_revision": try #require(line["revision"]),
            "first_line_id": try #require(line["id"]), "first_line_author_id": author,
            "first_line": try #require(line["text"]), "title": try #require(title["p_title"]),
            "title_revision": revision, "titled_by_user_id": author,
        ]
        let page = try opened(.stories, ["stories": [item]], pair.bob)
        let summary = try #require((page["stories"] as? [Row])?.first)
        #expect(summary["first_line"] as? String == "En hemmelig setning")
        #expect(summary["title"] as? String == "Historien")
        let start = UUID().uuidString
        let choice = try request(.start, [
            "p_story_id": story.uuidString, "p_client_operation_id": start, "p_opening_id": "snow",
            "p_opening_text": "Det snødde hele dagen.",
        ], pair.alice)
        item["first_line_revision"] = start
        item["first_line_id"] = NSNull()
        item["first_line"] = choice["p_opening_text"]
        let second = try opened(.stories, ["stories": [item]], pair.bob)
        let next = try #require((second["stories"] as? [Row])?.first)
        #expect(next["first_line"] as? String == "Det snødde hele dagen.")
    }

    @Test func hiddenPartRejectsEvenAValidIdeaAndOpensAtTheReveal() throws {
        let pair = try EncryptionFixture.makePair()
        let author = try pair.alice.requireIdentity().userID.uuidString
        let partner = try pair.bob.requireIdentity().userID.uuidString
        let figure = UUID().uuidString
        let part = UUID()
        let revision = UUID().uuidString
        let choice = try request(.part, [
            "p_part_id": part.uuidString, "p_figure_id": figure, "p_part_index": 0,
            "p_client_operation_id": revision, "p_idea_id": "head-dragon", "p_idea_text": "en drage",
        ], pair.alice)
        var head: Row = ["id": part.uuidString, "drawer_user_id": author, "part_index": 0]
        var state = try screen(pair.bob)
        state["recent_figures"] = [Row]()
        var row: Row = ["id": figure, "starter_user_id": author, "parts": [head]]
        state["current_figure"] = row
        _ = try opened(.figureState, state, pair.bob)
        head["idea_revision"] = revision
        head["idea"] = ["id": try #require(choice["p_idea_id"]), "text": try #require(choice["p_idea_text"])]
        row["parts"] = [head]
        state["current_figure"] = row
        #expect(throws: ContentProtectionError.wrongContext) { try opened(.figureState, state, pair.bob) }
        head["drawing_accessibility_text"] = try MediaDescriptionProtection.seal(
            "Et grønt hode", object: part, revision: UUID(), encryption: pair.alice
        )
        let rest: [Row] = (1...3).map { index in
            ["id": UUID().uuidString, "part_index": index, "drawer_user_id": index == 2 ? author : partner]
        }
        row["parts"] = [head] + rest
        row["finished_at"] = "2026-12-01T00:00:00.000Z"
        let result = try opened(.figure, row, pair.bob)
        let revealed = try #require((result["parts"] as? [Row])?.first)
        #expect((revealed["idea"] as? Row)?["text"] as? String == "en drage")
        #expect(revealed["drawing_accessibility_text"] as? String == "Et grønt hode")
    }

    @Test func favoritesVerifyTheTargetAndAuthorForNamesAndTitles() throws {
        let pair = try EncryptionFixture.makePair()
        let author = try pair.alice.requireIdentity().userID.uuidString
        let figure = UUID().uuidString
        let story = UUID().uuidString
        let revision = UUID().uuidString
        let name = try request(.seen, ["p_name": "Ada", "p_figure_id": figure], pair.alice)
        let title = try request(.title, [
            "p_story_id": story, "p_client_operation_id": revision, "p_title": "Snø",
        ], pair.alice)
        var items: [Row] = [
            ["kind": "corpse_figure", "target_id": figure,
             "summary": ["title_author": author, "title": try #require(name["p_name"])]],
            ["kind": "story_chain_story", "target_id": story,
             "summary": ["title_author": author, "title": try #require(title["p_title"]), "title_revision": revision]],
            ["kind": "memory", "summary": ["title": "unchanged"]],
        ]
        func titles(_ rows: [Row]) throws -> [String] {
            let data = try JSONSerialization.data(withJSONObject: rows)
            let live = try ContentWire.live(data, path: Route.favorites.rawValue, encryption: pair.bob)
            let opened = try #require(JSONSerialization.jsonObject(with: live) as? [Row])
            return opened.compactMap { ($0["summary"] as? Row)?["title"] as? String }
        }
        #expect(try titles(items) == ["Ada", "Snø", "unchanged"])
        items[0]["target_id"] = story
        #expect(throws: ContentProtectionError.wrongContext) { try titles(items) }
    }
}

nonisolated extension CreationGameProtectionTests {
    func finishedStory(_ author: PaeoniaEncryption) throws -> Row {
        let story = UUID()
        let revision = UUID().encryptionID
        let owner = try author.requireIdentity().userID.encryptionID
        let lineID = UUID().encryptionID
        let lineRevision = UUID().encryptionID
        let fields = try request(.line, [
            "p_story_id": story.encryptionID, "p_line_id": lineID, "p_client_operation_id": lineRevision,
            "p_text": "It started in winter.",
        ], author)
        let line: Row = [
            "id": lineID, "revision": lineRevision, "author_user_id": owner, "number": 1,
            "text": try #require(fields["p_text"]),
        ]
        let title = try request(.title, [
            "p_story_id": story.encryptionID, "p_client_operation_id": revision, "p_title": "Snow",
        ], author)
        return [
            "id": story.encryptionID, "state": "finished", "starter_user_id": owner, "lines": [line],
            "title": try #require(title["p_title"]), "title_revision": revision, "titled_by_user_id": owner,
        ]
    }

    func summary(_ story: Row) throws -> Row {
        var row = story
        let line = try #require((row.removeValue(forKey: "lines") as? [Row])?.first)
        row["first_line_revision"] = line["revision"]
        row["first_line_id"] = line["id"]
        row["first_line_author_id"] = line["author_user_id"]
        row["first_line"] = line["text"]
        return row
    }

    @Test func previousStoryAndSavedTitleNeverBlockANewStoryOrMaskChangesToTheOldTitle() throws {
        let tests = GameHistoryRecoveryTests()
        let reset = GameHistoryRecoveryTests.Reset()
        let old = try finishedStory(reset.bob)
        let new = try finishedStory(reset.reader)
        var state = reset.screen
        state["previous_story"] = old
        state["current_story"] = new
        let live = try opened(.storyState, state, reset.reader)
        #expect(live["previous_story"] is NSNull && (live["current_story"] as? Row)?["title"] as? String == "Snow")
        let page = try opened(.stories, ["stories": [try summary(old), try summary(new)]], reset.reader)
        #expect((page["stories"] as? [Row])?.count == 1)
        #expect(try tests.open(tests.chat, ["kind": "story_chain", "result": old], reset.reader) is NSNull)
        let favorites: [Row] = try [old, new].map { story in
            let title: Row = [
                "title": try #require(story["title"]), "title_author": try #require(story["titled_by_user_id"]),
                "title_revision": try #require(story["title_revision"]), "number": 4,
            ]
            return ["target_id": try #require(story["id"]), "kind": "story_chain_story", "summary": title]
        }
        let saved = try #require(tests.open(tests.favorites, favorites, reset.reader) as? [Row])
        #expect((saved.first?["summary"] as? Row)?["unreadable"] as? Bool == true)
        #expect((saved.last?["summary"] as? Row)?["title"] as? String == "Snow")
        var forged = try summary(old)
        forged["title"] = try tests.changed(old["title"])
        #expect(throws: ContentProtectionError.invalidSignature) {
            try opened(.stories, ["stories": [forged]], reset.reader)
        }
        var active = old
        active["state"] = "writing"
        state["current_story"] = active
        #expect(throws: ContentProtectionError.missingKey) { try opened(.storyState, state, reset.reader) }
    }

    func creature(_ author: PaeoniaEncryption) throws -> Row {
        let id = UUID().encryptionID
        let identity = try author.requireIdentity()
        let partner = try #require(identity.partnerID)
        let parts: [Row] = try (0...3).map { index -> Row in
            let drawer = index.isMultiple(of: 2) ? identity.userID : partner
            let part = UUID()
            var row: Row = ["id": part.encryptionID, "part_index": index, "drawer_user_id": drawer.encryptionID]
            if index == 0 {
                row["drawing_accessibility_text"] = try MediaDescriptionProtection.seal(
                    "A blue dragon", object: part, revision: UUID(), encryption: author
                )
            }
            return row
        }
        return [
            "id": id, "starter_user_id": identity.userID.encryptionID, "parts": parts,
            "finished_at": "2026-12-12T00:00:00Z",
        ]
    }

    @Test func unreadableCreatureDescriptionsDoNotStallTheRevealOrHideAnInvalidLaterPart() throws {
        let tests = GameHistoryRecoveryTests()
        let reset = GameHistoryRecoveryTests.Reset()
        var old = try creature(reset.bob)
        let fresh = try creature(reset.reader)
        let page = try opened(.figures, ["figures": [old, fresh]], reset.reader)
        let figures = try #require(page["figures"] as? [Row])
        #expect(figures.count == 1 && figures.first?["id"] as? String == fresh["id"] as? String)
        var state = reset.screen
        state["current_figure"] = NSNull()
        state["recent_figures"] = [old, fresh]
        let shown = try opened(.figureState, state, reset.reader)
        #expect((shown["recent_figures"] as? [Row])?.count == 1)
        #expect(try tests.open(tests.chat, ["kind": "exquisite_corpse", "result": old], reset.reader) is NSNull)
        var parts = try #require(old["parts"] as? [Row])
        parts[3]["drawing_accessibility_text"] = parts[0]["drawing_accessibility_text"]
        old["parts"] = parts
        #expect(throws: ContentProtectionError.wrongContext) { try opened(.figures, ["figures": [old]], reset.reader) }
    }
}
