import Foundation
import Testing
@testable import PaeoniaApp

/// The server is simulated as in `PiccanteProtectionTests`.
nonisolated struct GuessMySpotProtectionTests {
    private typealias Row = [String: Any]

    private func send(
        _ who: PaeoniaEncryption, round: UUID, operation: UUID, latitude: Double = 59.911491
    ) throws -> Row {
        var args: Row = [
            "p_round_id": round.uuidString, "p_round_number": 1, "p_media_asset_id": UUID().uuidString,
            "p_latitude": latitude, "p_longitude": 10.757933, "p_place_name": "  CANARY   Opera  ",
            "p_place_city": "Oslo",
            "p_place_country_code": "NO", "p_taken_on": "2026-06-01", "p_client_operation_id": operation.uuidString
        ]
        try SecretGameProtection.protect(
            path: "guessMySpot:send_guess_my_spot_photo", arguments: &args, encryption: who)
        return args
    }

    private func guess(_ who: PaeoniaEncryption, round: UUID, operation: UUID) throws -> Row {
        var args: Row = ["p_round_id": round.uuidString, "p_latitude": 60.39299, "p_longitude": 5.32415,
                         "p_client_operation_id": operation.uuidString]
        try SecretGameProtection.protect(
            path: "guessMySpot:submit_guess_my_spot_guess", arguments: &args, encryption: who)
        return args
    }

    private func spotRound(
        _ round: UUID, sender: UUID, guesser: UUID, spot: (String, UUID)?, guess: (String, UUID)? = nil,
        description: String? = nil
    ) -> Row {
        [
            "id": round.encryptionID, "round_number": 1, "sender_user_id": sender.encryptionID,
            "guesser_user_id": guesser.encryptionID, "photo_media_asset_id": UUID().encryptionID,
            "spot_latitude": NSNull(), "spot_longitude": NSNull(), "place_name": NSNull(), "place_city": NSNull(),
            "place_country_code": NSNull(), "taken_on": NSNull(),
            "guess_latitude": NSNull(), "guess_longitude": NSNull(),
            "sealed_spot": spot?.0 ?? NSNull(), "spot_revision": spot?.1.encryptionID ?? NSNull(),
            "sealed_guess": guess?.0 ?? NSNull(), "guess_revision": guess?.1.encryptionID ?? NSNull(),
            "distance_m": NSNull(), "points": NSNull(), "photo_accessibility_text": description ?? NSNull(),
            "sent_at": "2026-12-14T00:00:00.000Z"
        ]
    }

    private func open(_ path: String, _ value: Any, as who: PaeoniaEncryption) throws -> Row {
        var result = value
        try SecretGameProtection.reveal(path: path, value: &result, encryption: who)
        return try #require(result as? Row)
    }

    @Test func theSpotStaysSealedUntilTheGuessAndBothPhonesMeasureTheRound() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let sender = try alice.requireIdentity().userID
        let guesser = try bob.requireIdentity().userID
        let round = UUID()
        let operation = UUID()
        let sent = try send(alice, round: round, operation: operation)
        let retry = try send(alice, round: round, operation: operation)
        #expect(sent["p_sealed_spot"] as? String == retry["p_sealed_spot"] as? String)
        #expect(throws: ContentProtectionError.conflictingRevision) {
            try send(alice, round: round, operation: operation, latitude: 60)
        }
        let text = try #require(String(bytes: JSONSerialization.data(withJSONObject: sent), encoding: .utf8))
        for marker in ["CANARY", "59.91", "Oslo", "2026-06-01"] { #expect(!text.contains(marker)) }
        let spot = try #require(sent["p_sealed_spot"] as? String)
        let path = "guessMySpot:submit_guess_my_spot_guess"

        let before = try open(path, spotRound(round, sender: sender, guesser: guesser, spot: nil), as: bob)
        #expect(before["spot_latitude"] is NSNull && before["place_name"] is NSNull && before["score_pending"] == nil)

        let pinOperation = UUID()
        let pin = try #require(guess(bob, round: round, operation: pinOperation)["p_sealed_guess"] as? String)
        let reserve = UUID()
        let description = try MediaDescriptionProtection.seal(
            "A lake at dusk", object: round, revision: reserve, encryption: alice)
        let guessed = spotRound(round, sender: sender, guesser: guesser, spot: (spot, operation),
                                guess: (pin, pinOperation),
                                description: description)
        for (who, viewer) in [("sender", alice), ("guesser", bob)] {
            let opened = try open(path, guessed, as: viewer)
            #expect(opened["spot_latitude"] as? Double == 59.911491, "\(who)")
            #expect(opened["place_name"] as? String == "CANARY Opera", "\(who)")
            #expect(opened["taken_on"] as? String == "2026-06-01", "\(who)")
            #expect(opened["guess_longitude"] as? Double == 5.32415, "\(who)")
            #expect(opened["score_pending"] as? Bool == true, "\(who)")
            #expect(opened["photo_accessibility_text"] as? String == "A lake at dusk", "\(who)")
            #expect(opened["sealed_spot"] == nil && opened["sealed_guess"] == nil, "\(who)")
        }
    }

    @Test func historyAndTheGameChatOpenTheSameRoundAndLeaveOtherGamesAlone() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let round = UUID()
        let operation = UUID()
        let pinOperation = UUID()
        let spot = try #require(send(alice, round: round, operation: operation)["p_sealed_spot"] as? String)
        let pin = try #require(guess(bob, round: round, operation: pinOperation)["p_sealed_guess"] as? String)
        let sender = try alice.requireIdentity().userID
        let guesser = try bob.requireIdentity().userID
        let guessed = spotRound(
            round, sender: sender, guesser: guesser, spot: (spot, operation), guess: (pin, pinOperation))
        let listing: Row = ["rounds": [guessed], "records": [:] as Row]
        let history = try open("guessMySpot:get_guess_my_spot_history", listing, as: bob)
        #expect(((history["rounds"] as? [Row])?.first)?["place_city"] as? String == "Oslo")
        let chat = try open(SecretGameProtection.conversation, ["kind": "guess_my_spot", "result": guessed], as: bob)
        #expect((chat["result"] as? Row)?["spot_longitude"] as? Double == 10.757933)
        let other = try open(SecretGameProtection.conversation, ["kind": "mind_meld", "result": ["word": "x"]], as: bob)
        #expect((other["result"] as? Row)?["word"] as? String == "x")
    }

    @Test func aForgedMisboundOrMixedRoundNeverOpens() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let sender = try alice.requireIdentity().userID
        let guesser = try bob.requireIdentity().userID
        let round = UUID()
        let operation = UUID()
        let path = "guessMySpot:send_guess_my_spot_photo"
        let forged = try #require(send(bob, round: round, operation: operation)["p_sealed_spot"] as? String)
        #expect(throws: (any Error).self) {
            try open(path, spotRound(round, sender: sender, guesser: guesser, spot: (forged, operation)), as: bob)
        }
        let spot = try #require(send(alice, round: round, operation: operation)["p_sealed_spot"] as? String)
        #expect(throws: (any Error).self) {
            try open(path, spotRound(round, sender: sender, guesser: guesser, spot: (spot, UUID())), as: bob)
        }
        #expect(throws: (any Error).self) {
            try open(path, spotRound(UUID(), sender: sender, guesser: guesser, spot: (spot, operation)), as: bob)
        }
        var mixed = spotRound(round, sender: sender, guesser: guesser, spot: (spot, operation))
        mixed["spot_latitude"] = 1.0
        #expect(throws: ContentProtectionError.malformed) { try open(path, mixed, as: bob) }
        let stranger = UUID()
        #expect(throws: ContentProtectionError.wrongContext) {
            try open(path, spotRound(round, sender: stranger, guesser: guesser, spot: (spot, operation)), as: bob)
        }
    }
}

nonisolated extension GuessMySpotProtectionTests {
    private func completed(_ sender: PaeoniaEncryption, _ guesser: PaeoniaEncryption) throws -> Row {
        let id = UUID()
        let spotID = UUID()
        let guessID = UUID()
        let spot = try #require(send(sender, round: id, operation: spotID)["p_sealed_spot"] as? String)
        let pin = try #require(guess(guesser, round: id, operation: guessID)["p_sealed_guess"] as? String)
        var row = try spotRound(
            id, sender: sender.requireIdentity().userID, guesser: guesser.requireIdentity().userID,
            spot: (spot, spotID), guess: (pin, guessID)
        )
        row["guessed_at"] = "2026-12-13T00:00:00Z"
        return row
    }

    @Test func aLostSpotCannotBlockTheNewOneOrHideAnInvalidPhotoClue() throws {
        let tests = GameHistoryRecoveryTests()
        let reset = GameHistoryRecoveryTests.Reset()
        var old = try completed(reset.bob, reset.alice)
        let fresh = try completed(reset.reader, reset.partner)
        let path = "guessMySpot:get_guess_my_spot_history"
        let page = try open(path, ["rounds": [old, fresh]], as: reset.reader)
        let rounds = try #require(page["rounds"] as? [Row])
        #expect(rounds.count == 1 && rounds.first?["id"] as? String == fresh["id"] as? String)
        let envelope: Row = ["kind": "guess_my_spot", "result": old]
        #expect(try tests.open(tests.chat, envelope, reset.reader) is NSNull)
        var state = reset.screen
        state["current_round"] = fresh
        state["previous_round"] = old
        let screen = try open("guessMySpot:get_guess_my_spot", state, as: reset.reader)
        #expect(screen["previous_round"] is NSNull)
        #expect((screen["current_round"] as? Row)?["place_city"] as? String == "Oslo")
        old["photo_accessibility_text"] = "plaintext"
        #expect(throws: ContentProtectionError.malformed) {
            try open(path, ["rounds": [old, fresh]], as: reset.reader)
        }
        old["photo_accessibility_text"] = NSNull()
        old["sealed_guess"] = try tests.changed(old["sealed_guess"])
        #expect(throws: ContentProtectionError.invalidSignature) {
            try open(path, ["rounds": [old, fresh]], as: reset.reader)
        }
        old["sealed_spot"] = NSNull()
        old["sealed_guess"] = NSNull()
        old["spot_latitude"] = 12.3
        #expect(throws: ContentProtectionError.malformed) { try open(path, ["rounds": [old]], as: reset.reader) }
    }
}

nonisolated extension GuessMySpotProtectionTests {
    @Test func withheldSpotShowsNeitherPinsNorPhotoCluesWhileNewResultsRemainReadable() throws {
        let tests = GameHistoryRecoveryTests()
        let reset = GameHistoryRecoveryTests.Reset()
        let fresh = try completed(reset.reader, reset.partner)
        let path = "guessMySpot:get_guess_my_spot_history"
        var hidden: Row = [
            "id": UUID().encryptionID, "sender_user_id": reset.pair.bob.id.encryptionID,
            "guesser_user_id": reset.pair.alice.id.encryptionID, "round_number": 3,
            "guessed_at": "2026-12-13T00:00:00Z", "points": 3, "distance_m": 5_400,
            "photo_media_asset_id": NSNull(), "photo_accessibility_text": NSNull(),
            "spot_latitude": NSNull(), "guess_latitude": NSNull(), "legacy_withheld": true,
        ]
        let page: Row = ["rounds": [hidden, fresh], "next_before_round_number": 3]
        let result = try open(path, page, as: reset.reader)
        #expect(result["next_before_round_number"] as? Int == 3)
        #expect((result["rounds"] as? [Row])?.compactMap { $0["place_city"] as? String } == ["Oslo"])
        let chat: Row = ["kind": "guess_my_spot", "result": hidden]
        #expect(try tests.open(tests.chat, chat, reset.reader) is NSNull)
        var screen = reset.screen
        screen["current_round"] = fresh
        screen["previous_round"] = hidden
        let live = "guessMySpot:get_guess_my_spot"
        let state = try #require(tests.open(live, screen, reset.reader, live: true) as? Row)
        #expect(state["previous_round"] is NSNull && state["current_round"] is Row)
        for field in ["spot_latitude", "guess_longitude", "place_name", "taken_on", "photo_media_asset_id",
                      "photo_accessibility_text", "photo_width", "sealed_guess", "spot_revision", "sender_user_id"] {
            let invalid = hidden.merging([field: UUID().encryptionID]) { _, new in new }
            #expect(throws: ContentProtectionError.wrongContext) {
                try open(path, ["rounds": [invalid]], as: reset.reader)
            }
        }
        #expect(throws: ContentProtectionError.wrongContext) {
            try open("guessMySpot:submit_guess_my_spot_guess", hidden, as: reset.reader)
        }
        hidden["guessed_at"] = NSNull()
        screen["current_round"] = hidden
        #expect(throws: ContentProtectionError.wrongContext) { try open(live, screen, as: reset.reader) }
    }
}
