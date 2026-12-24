import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct BoardProtectionTests {
    typealias Row = [String: Any]
    typealias Route = BoardProtection.Route

    /// Through JSON both ways, so numbers and nulls look the way the wire has them.
    private func wire(_ row: Row) throws -> Row {
        let data = try JSONSerialization.data(withJSONObject: row)
        return try #require(JSONSerialization.jsonObject(with: data) as? Row)
    }

    private func protect(_ route: Route, _ input: Row, _ device: PaeoniaEncryption) throws -> Row {
        var arguments = try wire(input)
        try BoardProtection.protect(path: route.rawValue, arguments: &arguments, encryption: device)
        return arguments
    }

    private func reveal(_ route: Route, _ input: Row, _ device: PaeoniaEncryption) throws -> Row {
        var value: Any = try wire(input)
        try BoardProtection.reveal(path: route.rawValue, value: &value, encryption: device)
        return try #require(value as? Row)
    }

    private struct SealedStake {
        let game: UUID
        let revision: UUID
        let starter: UUID
        let value: String
    }

    private func sealStake(
        _ text: String, _ device: PaeoniaEncryption, game: UUID = UUID(), number: Int = 1
    ) throws -> SealedStake {
        let revision = UUID()
        let input: Row = [
            "p_game_id": game.uuidString, "p_expected_version": 1, "p_move": 3, "p_stake": text,
            "p_game_number": number, "p_client_operation_id": revision.uuidString,
        ]
        let first = try protect(.move, input, device)
        let value = try #require(first["p_stake"] as? String)
        #expect(value.hasPrefix("p1.s."))
        #expect(!value.contains(text.trimmingCharacters(in: .whitespaces)))
        // A retry of the same operation sends the same bytes.
        #expect(try protect(.move, input, device)["p_stake"] as? String == value)
        #expect(first["p_game_number"] as? Int == number)
        return try SealedStake(game: game, revision: revision, starter: device.requireIdentity().userID, value: value)
    }

    private func gameRow(_ stake: SealedStake, number: Int = 1) -> Row {
        [
            "id": stake.game.uuidString, "kind": "connect_four", "game_number": number, "moves": [3],
            "first_user_id": stake.starter.uuidString, "stake_by_user_id": stake.starter.uuidString,
            "stake": stake.value, "stake_revision": stake.revision.uuidString, "previous": NSNull(),
        ]
    }

    @Test func stakeIsSealedForItsGameAndOpensOnlyThere() throws {
        let pair = try EncryptionFixture.makePair()
        let stake = try sealStake("  Loser makes coffee  ", pair.alice)
        let row = gameRow(stake)
        #expect(try reveal(.move, row, pair.bob)["stake"] as? String == "Loser makes coffee")
        #expect(try reveal(.ensure, row, pair.alice)["stake"] as? String == "Loser makes coffee")

        let bob = try pair.bob.requireIdentity()
        let screen: Row = [
            "user_id": bob.userID.uuidString, "partner_user_id": try #require(bob.partnerID).uuidString,
            "couple_id": try #require(bob.coupleID).uuidString, "data_epoch": "1", "games": [row],
        ]
        let games = try #require(try reveal(.games, screen, pair.bob)["games"] as? [Row])
        #expect(games.first?["stake"] as? String == "Loser makes coffee")
        var foreign = screen
        foreign["couple_id"] = UUID().uuidString
        #expect(throws: ContentProtectionError.wrongContext) { try reveal(.games, foreign, pair.bob) }

        let changes: [Row] = [
            ["id": UUID().uuidString], ["game_number": 2], ["stake_revision": UUID().uuidString],
            ["first_user_id": bob.userID.uuidString, "stake_by_user_id": bob.userID.uuidString],
            ["stake_by_user_id": bob.userID.uuidString], ["stake_revision": NSNull()],
        ]
        for change in changes {
            let tampered = row.merging(change) { _, new in new }
            #expect(throws: (any Error).self) { try reveal(.move, tampered, pair.bob) }
        }
        let untrusted = try EncryptionFixture.makePair()
        #expect(throws: (any Error).self) { try reveal(.move, row, untrusted.bob) }
    }

    @Test func previousGameHistoryAndGameChatOpenTheStakeOfTheirGameNumber() throws {
        let pair = try EncryptionFixture.makePair()
        let game = UUID()
        let stake = try sealStake("Dinner", pair.alice, game: game)
        let ending: Row = [
            "game_number": 1, "first_user_id": stake.starter.uuidString, "moves": [3],
            "stake": stake.value, "stake_revision": stake.revision.uuidString,
        ]
        var current = gameRow(stake, number: 2)
        current["stake"] = NSNull()
        current["stake_revision"] = NSNull()
        current["stake_by_user_id"] = NSNull()
        current["first_user_id"] = try pair.bob.requireIdentity().userID.uuidString
        current["previous"] = ending
        let revealed = try reveal(.rematch, current, pair.bob)
        #expect((revealed["previous"] as? Row)?["stake"] as? String == "Dinner")
        #expect(revealed["stake"] is NSNull)
        // The ending of game 1 can't be passed off as game 3's.
        var replayed = current
        replayed["previous"] = ending.merging(["game_number": 3]) { _, new in new }
        #expect(throws: (any Error).self) { try reveal(.rematch, replayed, pair.bob) }

        let entry = ending.merging(["game_id": game.uuidString]) { _, new in new }
        let page = try reveal(.history, ["games": [entry], "next_before_game_number": NSNull()], pair.bob)
        #expect((page["games"] as? [Row])?.first?["stake"] as? String == "Dinner")
        var chat: Any = try wire(entry)
        try BoardProtection.revealHistoryGame(&chat, encryption: pair.alice)
        #expect((chat as? Row)?["stake"] as? String == "Dinner")
        var moved: Any = try wire(entry.merging(["game_id": UUID().uuidString]) { _, new in new })
        #expect(throws: (any Error).self) { try BoardProtection.revealHistoryGame(&moved, encryption: pair.bob) }
    }

    @Test func plaintextStakesAreDroppedAndBadStakesNeverLeave() throws {
        let pair = try EncryptionFixture.makePair()
        let alice = try pair.alice.requireIdentity().userID.uuidString
        let plain: Row = [
            "id": UUID().uuidString, "game_number": 1, "first_user_id": alice, "stake": "Plaintext stake",
            "stake_revision": NSNull(), "previous": NSNull(),
        ]
        #expect(try reveal(.move, plain, pair.bob)["stake"] is NSNull)
        let entry: Row = ["game_id": NSNull(), "game_number": 1, "first_user_id": alice, "stake": "Plaintext stake"]
        #expect((try reveal(.history, ["games": [entry]], pair.bob)["games"] as? [Row])?.first?["stake"] is NSNull)

        let base: Row = [
            "p_game_id": UUID().uuidString, "p_move": 0, "p_game_number": 1, "p_client_operation_id": UUID().uuidString,
        ]
        for bad in [String(repeating: "x", count: 61), "two\nlines"] {
            #expect(throws: ContentProtectionError.malformed) {
                try protect(.move, base.merging(["p_stake": bad]) { _, new in new }, pair.alice)
            }
        }
        let pizzas = base.merging(["p_stake": String(repeating: "🍕", count: 60)]) { _, new in new }
        #expect(try protect(.move, pizzas, pair.alice)["p_stake"] != nil)
        var noNumber = base.merging(["p_stake": "Dinner"]) { _, new in new }
        noNumber.removeValue(forKey: "p_game_number")
        #expect(throws: ContentProtectionError.malformed) { try protect(.move, noNumber, pair.alice) }
        let blank = try protect(.move, base.merging(["p_stake": "   "]) { _, new in new }, pair.alice)
        #expect(blank["p_stake"] == nil && blank["p_game_number"] == nil)
        let unstaked = try protect(.move, base, pair.alice)
        #expect(unstaked["p_stake"] == nil && unstaked["p_game_number"] == nil)
        pair.alice.lock()
        #expect(throws: ContentProtectionError.locked) {
            try protect(.move, base.merging(["p_stake": "Dinner"]) { _, new in new }, pair.alice)
        }
    }

    private func sealMark(_ data: Data, _ device: PaeoniaEncryption) throws -> Row {
        let revision = UUID()
        let input: Row = ["p_drawing": data.base64EncodedString(), "p_revision": revision.uuidString]
        let sealed = try protect(.setMark, input, device)
        let value = try #require(sealed["p_drawing"] as? String)
        #expect(value != data.base64EncodedString())
        return ["drawing": value, "drawing_revision": revision.uuidString, "updated_at": "2026-12-14T12:00:00.000Z"]
    }

    @Test func marksAreSealedForTheirOwnerAndOpenForThePartner() throws {
        let pair = try EncryptionFixture.makePair()
        let drawing = Data("synthetic PKDrawing bytes".utf8)
        let mark = try sealMark(drawing, pair.alice)
        let bob = try pair.bob.requireIdentity()
        let seen = try reveal(.marks, ["user_id": bob.userID.uuidString, "mine": NSNull(), "partner": mark], pair.bob)
        let partner = try #require(seen["partner"] as? Row)
        #expect(partner["drawing"] as? String == drawing.base64EncodedString())
        #expect(partner["needs_sharing"] as? Bool == false)
        #expect(seen["mine"] is NSNull)
        let alice = try pair.alice.requireIdentity().userID.uuidString
        let own = try reveal(.marks, ["user_id": alice, "mine": mark, "partner": NSNull()], pair.alice)
        #expect((own["mine"] as? Row)?["drawing"] as? String == drawing.base64EncodedString())

        // Alice's mark offered as Bob's own, under another revision, or to someone else.
        #expect(throws: (any Error).self) {
            try reveal(.marks, ["user_id": bob.userID.uuidString, "mine": mark, "partner": NSNull()], pair.bob)
        }
        let moved = mark.merging(["drawing_revision": UUID().uuidString]) { _, new in new }
        #expect(throws: (any Error).self) {
            try reveal(.marks, ["user_id": bob.userID.uuidString, "mine": NSNull(), "partner": moved], pair.bob)
        }
        #expect(throws: ContentProtectionError.wrongContext) {
            try reveal(.marks, ["user_id": alice, "mine": NSNull(), "partner": NSNull()], pair.bob)
        }
        let plain: Row = ["drawing": drawing.base64EncodedString(), "updated_at": "2026-12-14T12:00:00.000Z"]
        let plainMarks: Row = ["user_id": bob.userID.uuidString, "mine": NSNull(), "partner": plain]
        #expect(try reveal(.marks, plainMarks, pair.bob)["partner"] is NSNull)

        #expect(throws: ContentProtectionError.malformed) {
            try protect(.setMark, ["p_drawing": "not base64!", "p_revision": UUID().uuidString], pair.alice)
        }
        #expect(throws: ContentProtectionError.malformed) {
            let large = Data(count: 48 * 1_024 + 1).base64EncodedString()
            return try protect(.setMark, ["p_drawing": large, "p_revision": UUID().uuidString], pair.alice)
        }
        #expect(throws: ContentProtectionError.malformed) {
            try protect(.setMark, ["p_drawing": drawing.base64EncodedString()], pair.alice)
        }
        let removal = try protect(.setMark, ["p_drawing": NSNull(), "p_revision": UUID().uuidString], pair.alice)
        #expect(removal["p_drawing"] is NSNull && removal["p_revision"] == nil)
    }

    @Test func aMarkDrawnBeforePairingStaysPersonalUntilSavedAgain() throws {
        let pair = EncryptionFixture.Pair()
        let paired = pair.session(for: pair.alice)
        let alone = EncryptionSession(
            identity: EncryptionIdentity(
                userID: pair.alice.id, deviceID: pair.alice.device, coupleID: nil, partnerID: nil, epochID: nil
            ),
            archiveID: paired.archiveID, archiveKey: paired.archiveKey, signingKey: paired.signingKey,
            archives: paired.archives, epochs: [:], signers: paired.signers
        )
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let before = PaeoniaEncryption(retries: ContentRetryStore(directory: directory.appending(path: "before")))
        before.install(alone)
        let after = PaeoniaEncryption(retries: ContentRetryStore(directory: directory.appending(path: "after")))
        after.install(paired)
        let bob = PaeoniaEncryption(retries: ContentRetryStore(directory: directory.appending(path: "bob")))
        bob.install(pair.session(for: pair.bob))

        let drawing = Data("drawn alone".utf8)
        let mark = try sealMark(drawing, before)
        #expect(try before.inspect(try #require(mark["drawing"] as? String)).binding.audience == .personal)
        let own = try reveal(.marks, ["user_id": pair.alice.id.uuidString, "mine": mark, "partner": NSNull()], after)
        let mine = try #require(own["mine"] as? Row)
        #expect(mine["drawing"] as? String == drawing.base64EncodedString())
        #expect(mine["needs_sharing"] as? Bool == true)
        #expect(throws: (any Error).self) {
            try reveal(.marks, ["user_id": pair.bob.id.uuidString, "mine": NSNull(), "partner": mark], bob)
        }
        let shared = try sealMark(drawing, after)
        #expect(try after.inspect(try #require(shared["drawing"] as? String)).binding.audience == .shared)
    }

    @Test func eachBoardRouteIsHandled() {
        for route in Route.allCases {
            #expect(BoardProtection.handles(route.rawValue))
        }
        #expect(!BoardProtection.handles("boardGames:play_review_demo_turn"))
    }
}
