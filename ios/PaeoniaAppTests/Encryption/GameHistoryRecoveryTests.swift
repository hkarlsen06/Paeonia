import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct GameHistoryRecoveryTests {
    typealias Row = [String: Any]
    let chat = "gameConversations:get_game_conversation"
    let favorites = "favorites:get_favorite_summaries"
    let drawings = "drawAndGuess:get_draw_and_guess_history"

    /// Alice starts over with a new device and archive. Both partners'
    /// signing certificates remain verified. Only the new epoch is usable.
    struct Reset {
        let pair = EncryptionFixture.Pair()
        let alice = PaeoniaEncryption.inMemory()
        let bob = PaeoniaEncryption.inMemory()
        let reader = PaeoniaEncryption.inMemory()
        let partner = PaeoniaEncryption.inMemory()
        let replacement = EncryptionFixture.Member()
        let epoch = UUID()
        let shared = SymmetricKey(size: .bits256)

        init() {
            alice.install(pair.session(for: pair.alice))
            bob.install(pair.session(for: pair.bob))
            reader.install(session())
            partner.install(EncryptionSession(
                identity: EncryptionIdentity(
                    userID: pair.bob.id, deviceID: pair.bob.device, coupleID: pair.couple,
                    partnerID: pair.alice.id, epochID: epoch
                ),
                archiveID: pair.bob.archive, archiveKey: pair.bob.key, signingKey: pair.bob.signing,
                archives: [pair.bob.archive: pair.bob.key], epochs: [epoch: shared], signers: session().signers
            ))
        }

        func session(
            epochID: UUID? = nil, trusted: Bool = true, active: Bool = true, couple: UUID? = nil
        ) -> EncryptionSession {
            let signer = VerifiedSigner(
                author: pair.alice.id, archive: replacement.archive, key: replacement.signing.publicKey
            )
            var signers = [replacement.device: signer, pair.alice.device: pair.alice.signer]
            if trusted { signers[pair.bob.device] = pair.bob.signer }
            return EncryptionSession(
                identity: EncryptionIdentity(
                    userID: pair.alice.id, deviceID: replacement.device, coupleID: couple ?? pair.couple,
                    partnerID: pair.bob.id, epochID: epochID ?? epoch
                ),
                archiveID: replacement.archive, archiveKey: replacement.key, signingKey: replacement.signing,
                archives: [replacement.archive: replacement.key], epochs: active ? [epoch: shared] : [:],
                signers: signers, hasReplacedKeys: true
            )
        }

        var screen: Row {
            [
                "user_id": pair.alice.id.encryptionID, "partner_user_id": pair.bob.id.encryptionID,
                "couple_id": pair.couple.encryptionID,
            ]
        }
    }

    func open(_ path: String, _ value: Any, _ device: PaeoniaEncryption, live: Bool = false) throws -> Any {
        if live {
            let data = try JSONSerialization.data(withJSONObject: value)
            let opened = try ContentWire.live(data, path: path, encryption: device)
            return try JSONSerialization.jsonObject(with: opened, options: .fragmentsAllowed)
        }
        let data = try JSONSerialization.data(withJSONObject: ["status": "success", "value": value])
        let opened = try ContentWire.response(data, path: path, encryption: device)
        let result = try #require(JSONSerialization.jsonObject(with: opened) as? Row)
        return try #require(result["value"])
    }

    func changed(_ value: Any?) throws -> String {
        let wire = try #require(value as? String)
        let suffix = try #require(wire.lastIndex(of: "."))
        var signature = try #require(Data(base64Encoded: String(wire[wire.index(after: suffix)...])))
        signature[0] ^= 1
        return String(wire[...suffix]) + signature.base64EncodedString()
    }

    func drawing(_ device: PaeoniaEncryption, word: String) throws -> Row {
        let id = UUID().encryptionID
        let identity = try device.requireIdentity()
        let binding = ContentBinding("draw_guess_word", object: id, revision: id)
        let text = word.padding(toLength: DrawGuessProtection.sealedTextBytes, withPad: " ", startingAt: 0)
        return [
            "id": id, "drawer_user_id": identity.userID.encryptionID,
            "guesser_user_id": try #require(identity.partnerID).encryptionID, "word": NSNull(),
            "sealed_word": try device.sealText(text, for: binding), "guesses": [String](),
            "sealed_guesses": [Row](), "drawing_accessibility_text": NSNull(),
        ]
    }

    @Test func drawingPageAndGameChatDropOnlyLostResultsAndKeepRecoverableHistory() throws {
        let reset = Reset()
        let old = try drawing(reset.bob, word: "old")
        let fresh = try drawing(reset.reader, word: "new")
        let page: Row = ["rounds": [old, fresh], "next_before_round_number": 18]
        let envelope: Row = ["kind": "draw_and_guess", "guesses": [String](), "result": old]
        for live in [false, true] {
            let shown = try #require(open(drawings, page, reset.reader, live: live) as? Row)
            #expect((shown["rounds"] as? [Row])?.compactMap { $0["word"] as? String } == ["new"])
            #expect(shown["next_before_round_number"] as? Int == 18)
            #expect(try open(chat, envelope, reset.reader, live: live) is NSNull)
        }
        #expect(try open("drawAndGuess:get_draw_and_guess_history_round", old, reset.reader) is NSNull)
        var restored = reset.session()
        restored.released[reset.pair.epoch] = try reset.pair.session(for: reset.pair.bob)
            .sharedKey(for: reset.pair.epoch)
        reset.reader.install(restored)
        let shown = try #require(open(drawings, page, reset.reader) as? Row)
        #expect((shown["rounds"] as? [Row])?.compactMap { $0["word"] as? String } == ["old", "new"])
        let conversation = try #require(open(chat, envelope, reset.reader) as? Row)
        #expect((conversation["result"] as? Row)?["word"] as? String == "old")
    }

    @Test func noMissingKeyExceptionForWrongScopeUnverifiedSignersOrLostCurrentAccess() throws {
        let reset = Reset()
        let old = try drawing(reset.bob, word: "old")
        let page: Row = ["rounds": [old]]
        reset.reader.install(reset.session(couple: UUID()))
        #expect(throws: ContentProtectionError.wrongContext) { try open(drawings, page, reset.reader) }
        reset.reader.install(reset.session(trusted: false))
        #expect(throws: ContentProtectionError.unverified) { try open(drawings, page, reset.reader) }
        reset.reader.install(reset.session(epochID: reset.pair.epoch, active: false))
        #expect(throws: ContentProtectionError.missingKey) { try open(drawings, page, reset.reader) }
        reset.reader.lock()
        #expect(throws: ContentProtectionError.locked) { try open(drawings, page, reset.reader) }
    }

    @Test func losingTheWordCannotHideAForgedGuessOrOpenAnActiveTurn() throws {
        let reset = Reset()
        var old = try drawing(reset.bob, word: "old")
        let round = try #require(old["id"] as? String)
        let guess = UUID().encryptionID
        let binding = ContentBinding("draw_guess_guess", object: round, revision: guess)
        let sealed = try reset.alice.sealText("x", for: binding)
        old["sealed_guesses"] = [["id": guess, "text": NSNull(), "sealed_text": try changed(sealed)] as Row]
        #expect(throws: ContentProtectionError.invalidSignature) {
            try open(drawings, ["rounds": [old]], reset.reader)
        }
        old["sealed_guesses"] = [["id": guess, "text": NSNull()] as Row]
        #expect(throws: ContentProtectionError.malformed) { try open(drawings, ["rounds": [old]], reset.reader) }
        old["attempts"] = [Row]()
        old["state"] = "guessing"
        var state = reset.screen
        state["current_round"] = old
        state["recent_rounds"] = [Row]()
        #expect(throws: ContentProtectionError.missingKey) {
            try open("drawAndGuess:get_draw_and_guess", state, reset.reader, live: true)
        }
        old["state"] = "solved"
        state["current_round"] = old
        let opened = try #require(open("drawAndGuess:get_draw_and_guess", state, reset.reader, live: true) as? Row)
        #expect(opened["current_round"] is NSNull)
    }
}

nonisolated extension GameHistoryRecoveryTests {
    private struct Page: Sendable {
        let ids: [Int]
        let next: Int?
    }

    @Test func pagingCrossesEmptyFilteredPagesButStopsOnARepeatedCursorOrReset() async throws {
        let reset = Reset()
        var requested = [Int?]()
        let page = try await GameHistoryPaging.load(
            before: nil, encryption: reset.reader, status: { ($0.ids.isEmpty, $0.next) }
        ) { cursor -> Page in
            requested.append(cursor)
            switch cursor {
            case nil: return Page(ids: [], next: 25)
            case 25: return Page(ids: [], next: 14)
            default: return Page(ids: [12], next: 11)
            }
        }
        #expect(requested == [nil, 25, 14])
        #expect(page.ids == [12] && page.next == 11)
        await #expect(throws: ContentProtectionError.malformed) {
            try await GameHistoryPaging.load(
                before: 11, encryption: reset.reader, status: { ($0.ids.isEmpty, $0.next) }
            ) { _ -> Page in Page(ids: [], next: 11) }
        }
        await #expect(throws: ContentProtectionError.revoked) {
            try await GameHistoryPaging.load(
                before: 11, encryption: reset.reader, status: { ($0.ids.isEmpty, $0.next) }
            ) { _ -> Page in
                reset.reader.lock()
                reset.reader.install(reset.session())
                return Page(ids: [10], next: nil)
            }
        }
    }

    @Test func favoriteAndRecordsPreserveCountsWithoutAnOldWord() throws {
        let reset = Reset()
        let rows = try [drawing(reset.bob, word: "old"), drawing(reset.reader, word: "new")].map { row -> Row in
            let id = try #require(row["id"])
            let sealed = try #require(row["sealed_word"])
            let author = try #require(row["drawer_user_id"])
            let summary: Row = [
                "title": NSNull(), "title_round_id": id, "sealed_title": sealed, "title_author": author, "number": 10,
            ]
            return ["kind": "game_round", "target_id": id, "summary": summary]
        }
        let saved = try #require(open(favorites, rows, reset.reader) as? [Row])
        let summaries = saved.compactMap { $0["summary"] as? Row }
        #expect(summaries.count == 2)
        #expect(summaries.first?["unreadable"] as? Bool == true && summaries.first?["title"] is NSNull)
        #expect(summaries.first?["number"] as? Int == 10)
        #expect(summaries.last?["title"] as? String == "new")
        let round = try drawing(reset.bob, word: "lost")
        var record = round
        record["round_id"] = record.removeValue(forKey: "id")
        let fastest: Row = ["fastest_solve_word": NSNull(), "fastest_solve_sealed_word": record, "wins": 9]
        let shown = try #require(open("drawAndGuess:get_draw_and_guess_records", ["partners": [fastest]],
                                      reset.reader) as? Row)
        let partner = try #require((shown["partners"] as? [Row])?.first)
        #expect(partner["wins"] as? Int == 9 && partner["fastest_solve_word"] is NSNull)
    }

    @Test func boardHistoryRetainsTheMovesWhenOnlyItsPrivateStakeIsLost() throws {
        let reset = Reset()
        let game = UUID()
        let revision = UUID()
        let binding = BoardProtection.stakeBinding(gameID: game, gameNumber: 8, revision: revision)
        let row: Row = [
            "game_id": game.encryptionID, "game_number": 8, "moves": [1, 4, 9],
            "stake": try reset.bob.sealText("old stake", for: binding), "stake_revision": revision.encryptionID,
            "first_user_id": reset.pair.bob.id.encryptionID,
        ]
        let page = try #require(open("boardGames:get_board_game_history", ["games": [row]], reset.reader) as? Row)
        let board = try #require((page["games"] as? [Row])?.first)
        #expect(board["moves"] as? [Int] == [1, 4, 9] && board["stake"] is NSNull)
        var invalid = row
        invalid["stake"] = try changed(row["stake"])
        #expect(throws: ContentProtectionError.invalidSignature) {
            try open("boardGames:get_board_game_history", ["games": [invalid]], reset.reader)
        }
    }
}

nonisolated extension GameHistoryRecoveryTests {
    @Test func aBoardWithoutAStakeAndAnEmptyDrawingRecordUsePlainNullWhileTheScoresSurvive() throws {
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

    @Test func liveGatewayFollowsTheServerCursorAcrossLostDrawingsAndKeepsTheStarredFilter() async throws {
        let reset = Reset()
        let host = "draw-\(UUID().encryptionID).test"
        let lost = try page(try drawing(reset.bob, word: "lost"), number: 10, next: 10)
        let first = try page(try drawing(reset.bob, word: "old"), number: 9, next: 9)
        let second = try page(try drawing(reset.reader, word: "new"), number: 8, next: 8)
        MediaStubURLProtocol.register(host: host) { request in
            guard request.path == "/api/query",
                  let body = try? JSONSerialization.jsonObject(with: request.body) as? Row,
                  body["path"] as? String == "drawAndGuess:get_draw_and_guess_history",
                  let args = body["args"] as? Row, args["p_starred_only"] as? Bool == true,
                  args["p_limit"] as? Int == 1 else { return nil }
            if args["p_before_round_number"] == nil { return lost }
            if args["p_before_round_number"] as? Int == 10 { return first }
            return args["p_before_round_number"] as? Int == 9 ? second : nil
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MediaStubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PaeoniaConvexClient(
            deploymentURL: try #require(URL(string: "https://\(host)")), session: session,
            encryption: reset.reader, tokenProvider: { "test" }
        )
        let result = try await LiveGamesGateway(client: client).loadDrawAndGuessHistory(
            starredOnly: true, beforeRoundNumber: nil, limit: 1
        )
        #expect(result.rounds.map(\.word) == ["new"])
        #expect(result.nextBeforeRoundNumber == 8)
    }

    private func page(_ row: Row, number: Int, next: Int) throws -> Data {
        let metadata: Row = [
            "round_number": number, "difficulty": "easy", "points": 1, "state": "solved",
            "drawing_media_asset_id": UUID().encryptionID, "speed_bonus": 0, "first_try_bonus": 0,
            "hints_used": 1, "attempt_count": 2, "personal_best": false, "started_at": "2026-12-14T00:00:00.000Z",
        ]
        let round = row.merging(metadata) { _, value in value }
        let page: Row = ["rounds": [round], "next_before_round_number": next]
        return try JSONSerialization.data(withJSONObject: ["status": "success", "value": page])
    }
}

nonisolated extension GameHistoryRecoveryTests {
    @Test func aLostPersonalMarkNeverBecomesASharingRequestAndDoesNotHideThePartnersMark() throws {
        let reset = Reset()
        let mine = UUID()
        let theirs = UUID()
        let old = try reset.alice.seal(Data([7]), for: BoardProtection.markBinding(
            owner: reset.pair.alice.id, revision: mine, audience: .personal
        ))
        let current = try reset.partner.seal(Data([8]), for: BoardProtection.markBinding(
            owner: reset.pair.bob.id, revision: theirs, audience: .shared
        ))
        let path = "boardGames:get_board_game_marks"
        var screen = reset.screen
        screen["mine"] = ["drawing": old, "drawing_revision": mine.encryptionID]
        screen["partner"] = ["drawing": current, "drawing_revision": theirs.encryptionID]
        let opened = try #require(open(path, screen, reset.reader, live: true) as? Row)
        #expect(opened["mine"] is NSNull)
        #expect((opened["partner"] as? Row)?["drawing"] as? String == Data([8]).base64EncodedString())
        screen["mine"] = ["drawing": try changed(old), "drawing_revision": mine.encryptionID]
        #expect(throws: ContentProtectionError.invalidSignature) { try open(path, screen, reset.reader) }
    }

    @Test func unavailableIsNeverAcceptedFromTheWireOrAReasonToIgnoreAWrongViewer() throws {
        let reset = Reset()
        var row = try drawing(reset.bob, word: "lost")
        let summary: Row = ["title": NSNull(), "unreadable": true]
        let favorite: Row = ["kind": "game_round", "target_id": try #require(row["id"]), "summary": summary]
        #expect(throws: ContentProtectionError.wrongContext) { try open(favorites, [favorite], reset.reader) }
        let path = "drawAndGuess:get_draw_and_guess"
        var screen = reset.screen
        screen["current_round"] = NSNull()
        screen["recent_rounds"] = [Row]()
        screen["user_id"] = reset.pair.bob.id.encryptionID
        #expect(throws: ContentProtectionError.wrongContext) { try open(path, screen, reset.reader) }
        row["guesser_user_id"] = UUID().encryptionID
        #expect(throws: ContentProtectionError.wrongContext) { try open(drawings, ["rounds": [row]], reset.reader) }
    }
}
