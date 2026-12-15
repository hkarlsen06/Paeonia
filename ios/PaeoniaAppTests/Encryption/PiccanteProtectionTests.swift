import Foundation
import Testing
@testable import PaeoniaApp

/// The server below is simulated: each test builds the rows the backend projects from what
/// `protect` sent, so these tests check the phone's half of the protocol.
nonisolated struct PiccanteProtectionTests {
    private typealias Row = [String: Any]
    private let hidePath = "piccante:hide_piccante_chili"
    private let note = "CANARY tea on Sunday"

    private func hide(_ who: PaeoniaEncryption, game: UUID, tile: Int, note: String?, operation: UUID) throws -> Row {
        var args: Row = [
            "p_game_id": game.uuidString, "p_expected_version": 3, "p_tile": tile, "p_note": note as Any? ?? NSNull(),
            "p_game_number": 1, "p_size": 3, "p_client_operation_id": operation.uuidString
        ]
        try SecretGameProtection.protect(path: hidePath, arguments: &args, encryption: who)
        return args
    }

    private func sealed(_ args: Row) throws -> Row { try #require(args["p_sealed_hide"] as? Row) }

    private func view(
        game: UUID, hides: [UUID: Row], mine: Row? = nil, openings: [(UUID, Int)] = [],
        sniff: (UUID, Int)? = nil, pending: (UUID, Int)? = nil, results: Bool = false
    ) throws -> Row {
        func opening(_ user: UUID, _ tile: Int) throws -> Row {
            let hide = try #require(hides[user])
            let value = try #require((hide["openings"] as? [String])?[tile])
            return ["user_id": user.encryptionID, "tile": tile, "value": value]
        }
        let hiders = hides.map { user, hide -> Row in
            ["user_id": user.encryptionID, "revision": hide["revision"] ?? NSNull(),
             "commitments": hide["commitments"] ?? NSNull()]
        }
        let ends = results ? hides.map { user, hide -> Row in
            ["user_id": user.encryptionID, "chili": hide["chili"] ?? NSNull(), "note": hide["note"] ?? NSNull()]
        } : []
        let own: Any = mine.map {
            ["chili": $0["chili"] ?? NSNull(), "note": $0["note"] ?? NSNull()] as Row
        } ?? NSNull()
        let sealed: Row = [
            "hiders": hiders, "mine": own,
            "openings": try openings.map { try opening($0.0, $0.1) },
            "sniff": try sniff.map { try opening($0.0, $0.1) } ?? NSNull(),
            "pending_bite": pending.map { ["tile": $0.1, "user_id": $0.0.encryptionID] } ?? NSNull(),
            "results": ends
        ]
        return [
            "id": game.encryptionID, "game_number": 1, "version": 4, "size": 3,
            "my_chili": NSNull(), "my_note": NSNull(),
            "my_sniff": NSNull(), "chilis": [], "bites": [], "phase": results ? "finished" : "biting", "sealed": sealed
        ]
    }

    private func reveal(_ game: Row, as who: PaeoniaEncryption) throws -> Row {
        var value: Any = game
        try SecretGameProtection.reveal(path: "piccante:get_piccante_result", value: &value, encryption: who)
        return try #require(value as? Row)
    }

    @Test func aHideCommitsToEveryTileAndRetriesSendTheSameBytes() throws {
        let (alice, _) = try EncryptionFixture.makePair()
        let game = UUID()
        let operation = UUID()
        let first = try hide(alice, game: game, tile: 4, note: note, operation: operation)
        let retry = try hide(alice, game: game, tile: 4, note: note, operation: operation)
        #expect(NSDictionary(dictionary: first).isEqual(to: retry))
        #expect(first["p_tile"] == nil && first["p_note"] == nil)
        #expect(Set(first.keys) == [
            "p_game_id", "p_expected_version", "p_game_number", "p_size", "p_client_operation_id", "p_sealed_hide",
        ])
        // A short word alone can occur in Base64. These canaries include a space.
        let text = try #require(String(bytes: JSONSerialization.data(withJSONObject: first), encoding: .utf8))
        #expect(!text.contains("CANARY tea") && !text.contains("tea on Sunday"))
        let hide = try sealed(first)
        #expect(Set(hide.keys) == ["revision", "commitments", "openings", "chili", "note"])
        let binding = ContentBinding(
            "piccante_note", object: game.encryptionID + ":1", revision: operation.encryptionID, audience: .gated
        )
        let opened = try alice.open(try #require(hide["note"] as? String), for: binding,
                                    author: alice.requireIdentity().userID)
        let padding = Data(repeating: 32, count: SecretGameProtection.noteBytes - note.utf8.count)
        #expect(opened == Data(note.utf8) + padding)
        #expect((hide["commitments"] as? [String])?.count == 9)
        #expect(Set(hide["commitments"] as? [String] ?? []).count == 9)
        #expect((hide["openings"] as? [String])?.count == 9)
        #expect(throws: (any Error).self) {
            try self.hide(alice, game: game, tile: 5, note: note, operation: operation)
        }
        #expect(throws: (any Error).self) { try self.hide(alice, game: game, tile: 9, note: nil, operation: UUID()) }
        #expect(throws: (any Error).self) {
            try self.hide(alice, game: game, tile: 1, note: String(repeating: "a", count: 61), operation: UUID())
        }
        #expect(throws: (any Error).self) {
            try self.hide(alice, game: game, tile: 1, note: "one\ntwo", operation: UUID())
        }
    }

    @Test func eachPhoneOpensOnlyWhatTheServerReleasedAndSettlesABite() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let me = try alice.requireIdentity().userID
        let partner = try bob.requireIdentity().userID
        let game = UUID()
        let mine = try sealed(hide(alice, game: game, tile: 0, note: note, operation: UUID()))
        let theirs = try sealed(hide(bob, game: game, tile: 0, note: nil, operation: UUID()))
        let hides = [me: mine, partner: theirs]

        let own = try reveal(view(game: game, hides: hides, mine: mine), as: alice)
        #expect(own["my_chili"] as? Int == 0)
        #expect(own["my_note"] as? String == note)
        #expect(own["sealed"] == nil && own["resolution"] == nil)
        let waiting = try reveal(view(game: game, hides: hides, mine: theirs), as: bob)
        #expect(waiting["my_chili"] as? Int == 0)
        #expect(waiting["my_note"] is NSNull)

        let pending = try reveal(view(game: game, hides: hides, mine: theirs,
                                      openings: [(me, 4), (partner, 4)], pending: (partner, 4)), as: bob)
        let resolution = try #require(pending["resolution"] as? Row)
        let settle = try #require(resolution["openings"] as? [Row])
        #expect(resolution["tile"] as? Int == 4)
        #expect(settle.map { $0["chili"] as? Bool } == [false, false])
        for entry in settle {
            let user = try #require((entry["user_id"] as? String).flatMap(UUID.init(uuidString:)))
            let salt = try #require(entry["salt"] as? String)
            #expect(salt.count == 32)
            let expected = try #require((hides[user]?["commitments"] as? [String])?[4])
            let bytes = try stride(from: 0, to: 32, by: 2).map { index -> UInt8 in
                let start = salt.index(salt.startIndex, offsetBy: index)
                return try #require(UInt8(salt[start..<salt.index(start, offsetBy: 2)], radix: 16))
            }
            let commitment = SecretGameProtection.TileCommitment(game: game, number: 1, hider: user)
            #expect(commitment.value(tile: 4, chili: false, salt: Data(bytes)) == expected)
        }

        let sniffed = try reveal(view(game: game, hides: hides, mine: theirs, sniff: (me, 0)), as: bob)
        #expect((sniffed["my_sniff"] as? Row)?["has_chili"] as? Bool == true)

        let finished = try reveal(view(game: game, hides: hides, mine: theirs, results: true), as: bob)
        let chilis = try #require(finished["chilis"] as? [Row])
        #expect(chilis.count == 2 && chilis.allSatisfy { $0["tile"] as? Int == 0 })
        #expect(chilis.contains { $0["note"] as? String == note })
        #expect(chilis.contains { $0["note"] is NSNull })
    }

    @Test func aSwappedTileForgedAuthorOrAlteredCommitmentNeverOpens() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let me = try alice.requireIdentity().userID
        let partner = try bob.requireIdentity().userID
        let game = UUID()
        let mine = try sealed(hide(alice, game: game, tile: 2, note: note, operation: UUID()))
        let theirs = try sealed(hide(bob, game: game, tile: 7, note: nil, operation: UUID()))
        var swapped = mine
        var openings = try #require(mine["openings"] as? [String])
        openings.swapAt(2, 3)
        swapped["openings"] = openings
        #expect(throws: (any Error).self) {
            try reveal(view(game: game, hides: [me: swapped, partner: theirs], openings: [(me, 3)]), as: bob)
        }
        #expect(throws: (any Error).self) {
            try reveal(view(game: game, hides: [me: theirs, partner: mine], openings: [(me, 3)]), as: bob)
        }
        var altered = mine
        var commitments = try #require(mine["commitments"] as? [String])
        commitments[3] = String(repeating: "0", count: 64)
        altered["commitments"] = commitments
        #expect(throws: ContentProtectionError.invalidSignature) {
            try reveal(view(game: game, hides: [me: altered, partner: theirs], openings: [(me, 3)]), as: bob)
        }
        var plain = try view(game: game, hides: [me: mine, partner: theirs])
        plain.removeValue(forKey: "sealed")
        plain["my_chili"] = 7
        #expect(throws: ContentProtectionError.malformed) { try reveal(plain, as: bob) }
    }
}

nonisolated extension PiccanteProtectionTests {
    @Test func resetKeepsTheNewBoardAndAGrantCanRestoreTheResultWithoutExposingTileKeys() throws {
        let tests = GameHistoryRecoveryTests()
        let reset = GameHistoryRecoveryTests.Reset()
        let game = UUID()
        let me = reset.pair.alice.id
        let partner = reset.pair.bob.id
        let mine = try sealed(hide(reset.alice, game: game, tile: 3, note: note, operation: UUID()))
        let theirs = try sealed(hide(reset.bob, game: game, tile: 8, note: nil, operation: UUID()))
        let hides = [me: mine, partner: theirs]
        let old = try view(game: game, hides: hides, mine: mine, openings: [(me, 3), (partner, 3)], results: true)
        let current: Row = ["id": game.encryptionID, "phase": "choosing", "chilis": [], "game_number": 2]
        var screen = reset.screen
        screen["unseen_result"] = old
        screen["game"] = current
        let path = "piccante:get_piccante"
        let shown = try #require(tests.open(path, screen, reset.reader, live: true) as? Row)
        #expect(shown["unseen_result"] is NSNull)
        #expect((shown["game"] as? Row)?["game_number"] as? Int == 2)
        let chat: Row = ["kind": "piccante", "result": old]
        #expect(try tests.open(tests.chat, chat, reset.reader) is NSNull)
        screen["game"] = try view(game: game, hides: hides, mine: mine)
        #expect(throws: ContentProtectionError.missingKey) { try tests.open(path, screen, reset.reader) }
        var granted = reset.session()
        for entry in [mine, theirs] {
            for key in ["note", "chili"] {
                let wire = try #require(entry[key] as? String)
                let header = try reset.reader.inspect(wire)
                granted.releasedItems[header.encoded.transcriptHash] = try reset.pair.session(for: reset.pair.bob)
                    .wrappingKey(for: header)
            }
        }
        reset.reader.install(granted)
        let opened = try #require(tests.open(tests.chat, chat, reset.reader) as? Row)
        #expect((opened["result"] as? Row)?["my_note"] as? String == note)
        #expect(((opened["result"] as? Row)?["chilis"] as? [Row])?.count == 2)
    }

    @Test func missingTileKeyDoesNotBypassTheSignatureOrTheResultDescriptor() throws {
        let tests = GameHistoryRecoveryTests()
        let reset = GameHistoryRecoveryTests.Reset()
        let game = UUID()
        let mine = try sealed(hide(reset.alice, game: game, tile: 3, note: note, operation: UUID()))
        var theirs = try sealed(hide(reset.bob, game: game, tile: 8, note: nil, operation: UUID()))
        var openings = try #require(theirs["openings"] as? [String])
        openings[3] = try tests.changed(openings[3])
        theirs["openings"] = openings
        let hides = [reset.pair.alice.id: mine, reset.pair.bob.id: theirs]
        var broken = try view(
            game: game, hides: hides, mine: mine, openings: [(reset.pair.bob.id, 3)], results: true
        )
        let path = "piccante:get_piccante_result"
        #expect(throws: ContentProtectionError.invalidSignature) { try tests.open(path, broken, reset.reader) }
        broken["sealed"] = nil
        #expect(throws: ContentProtectionError.malformed) { try tests.open(path, broken, reset.reader) }
    }
}

nonisolated extension PiccanteProtectionTests {
    @Test func withheldPiccanteAllowsTheNextBoardButNeverDropsAPendingBite() throws {
        let tests = GameHistoryRecoveryTests()
        let reset = GameHistoryRecoveryTests.Reset()
        let game = UUID()
        let me = reset.pair.alice.id
        let other = reset.pair.bob.id
        let mine = try sealed(hide(reset.reader, game: game, tile: 3, note: note, operation: UUID()))
        let theirs = try sealed(hide(reset.partner, game: game, tile: 8, note: nil, operation: UUID()))
        let active = try view(game: game, hides: [me: mine, other: theirs], mine: mine)
        let bite: Row = ["tile": 3, "user_id": other.encryptionID, "play_at": "2026-12-13T00:00:00Z"]
        var hidden: Row = [
            "id": game.encryptionID, "starter_user_id": me.encryptionID, "phase": "finished",
            "winner_user_id": me.encryptionID, "loser_user_id": other.encryptionID,
            "finished_at": "2026-12-13T00:00:01Z", "my_chili": NSNull(), "my_note": NSNull(), "my_sniff": NSNull(),
            "bites": [bite], "chilis": [Row](), "legacy_withheld": true,
        ]
        var screen = reset.screen
        screen["game"] = active
        screen["unseen_result"] = hidden
        let path = "piccante:get_piccante"
        let result = try #require(tests.open(path, screen, reset.reader, live: true) as? Row)
        #expect(result["unseen_result"] is NSNull && (result["game"] as? Row)?["my_note"] as? String == note)
        let chat: Row = ["kind": "piccante", "result": hidden]
        #expect(try tests.open(tests.chat, chat, reset.reader) is NSNull)
        let detail = "piccante:get_piccante_result"
        for field in ["sealed", "my_note", "chilis", "my_sniff", "resolution", "winner_user_id"] {
            let invalid = hidden.merging([field: UUID().encryptionID]) { _, new in new }
            #expect(throws: ContentProtectionError.wrongContext) { try tests.open(detail, invalid, reset.reader) }
        }
        hidden["phase"] = "biting"
        hidden["winner_user_id"] = NSNull()
        hidden["loser_user_id"] = NSNull()
        #expect(try tests.open(detail, hidden, reset.reader) is NSNull)
        hidden["finished_at"] = NSNull()
        screen["game"] = hidden
        #expect(throws: ContentProtectionError.wrongContext) { try tests.open(path, screen, reset.reader) }
    }
}
