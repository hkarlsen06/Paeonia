import Foundation
import Testing
@testable import PaeoniaApp

nonisolated struct DataExportHiddenGameTests {
    private typealias Row = DataExportFixture.Row
    private let fixture = DataExportFixture()
    private let round = UUID().encryptionID
    private var revision: String { fixture.revision.encryptionID }
    private var partner: String { fixture.pair.bob.id.encryptionID }

    private func wire(
        _ kind: String, _ text: String, bytes: Int, other: Bool = false, gated: Bool = false, object: String? = nil
    ) throws -> String {
        let field = ContentBinding(
            kind, object: object ?? round, revision: revision, audience: gated ? .gated : .shared
        )
        let encryption = PaeoniaEncryption()
        let pair = fixture.pair
        encryption.install(pair.session(for: other ? pair.bob : pair.alice))
        let data = Data(text.utf8) + Data(repeating: 32, count: bytes - text.utf8.count)
        return try encryption.sealEphemeral(data, for: field)
    }

    private func open(_ table: String, _ row: Row) throws -> Row {
        let reader = try fixture.reader(workspace: DataExportWorkspace())
        return try reader.readable(row, table: table) { _ in Issue.record("Unexpected omission") }
    }

    @Test func mindMeldExportsOnlyTheAuthorsPaddedWord() throws {
        let table = "mind_meld_words"
        var row: Row = [
            "couple_id": fixture.pair.couple.encryptionID, "round_id": round,
            "user_id": fixture.userID, "word_revision": revision,
            "sealed_word": try wire("mind_meld_word", "Øy", bytes: 128, gated: true)
        ]
        let result = try open(table, row)
        #expect(result["word"] as? String == "Øy")
        #expect(result["word_revision"] == nil)
        row["word_tags"] = ["exact": "never exported"]
        #expect(throws: DataExportServiceError.integrity) { try open(table, row) }
        row["word_tags"] = nil
        row["sealed_word"] = try wire("mind_meld_word", "Øy", bytes: 128, other: true, gated: true)
        #expect(throws: DataExportServiceError.integrity) { try open(table, row) }
    }

    @Test func anotherPlayersSpotRequiresMySignedGuessForThisRound() throws {
        let table = "consensio_rounds"
        let topic = #"{"subject":"Farger","left_end":"Blå","right_end":"Rød"}"#
        var row: Row = [
            "id": round, "couple_id": fixture.pair.couple.encryptionID,
            "placer_user_id": partner, "guesser_user_id": fixture.userID,
            "content_revision": revision, "sealed_topic": try wire("consensio_topic", topic, bytes: 768, other: true)
        ]
        let before = try open(table, row)
        #expect(before["subject"] as? String == "Farger")
        #expect(before["spot"] == nil)
        row["sealed_spot"] = try wire("consensio_spot", "041", bytes: 3, other: true, gated: true)
        #expect(throws: DataExportServiceError.integrity) { try open(table, row) }
        row["guessed_at"] = "2026-01-01T00:00:00.123Z"
        row["points"] = 5
        row["distance"] = 2
        row["guess_revision"] = revision
        #expect(throws: DataExportServiceError.integrity) { try open(table, row) }
        row["sealed_guess"] = try wire("consensio_guess", "039", bytes: 3, object: UUID().encryptionID)
        #expect(throws: DataExportServiceError.integrity) { try open(table, row) }
        row["sealed_guess"] = try wire("consensio_guess", "039", bytes: 3)
        let result = try open(table, row)
        #expect(result["spot"] as? Int == 41)
        #expect(result["guess"] as? Int == 39)
        for field in ["content_revision", "guess_revision"] {
            #expect(result[field] == nil)
            row[field] = UUID().encryptionID
            #expect(throws: DataExportServiceError.integrity) { try open(table, row) }
            row[field] = revision
        }
        row["points"] = 4
        #expect(throws: DataExportServiceError.integrity) { try open(table, row) }
    }

    @Test func aGuessWithABadSignatureCannotReleaseTheOtherPlayersSpot() throws {
        let topic = #"{"subject":"colors"}"#
        let guess = try wire("consensio_guess", "039", bytes: 3)
        var row: Row = [
            "id": round, "couple_id": fixture.pair.couple.encryptionID,
            "placer_user_id": partner, "guesser_user_id": fixture.userID,
            "content_revision": revision, "guess_revision": revision, "guessed_at": "2026-01-01T00:00:00.123Z",
            "sealed_topic": try wire("consensio_topic", topic, bytes: 768, other: true),
            "sealed_guess": try fixture.badSignature(guess),
            "sealed_spot": try wire("consensio_spot", "041", bytes: 3, other: true, gated: true)
        ]
        let reader = try fixture.reader(workspace: DataExportWorkspace())
        var gaps = [DataExportGap]()
        let result = try reader.readable(row, table: "consensio_rounds") { gaps.append($0) }
        #expect(gaps.map(\.field) == ["guess", "spot"])
        #expect(gaps.allSatisfy { $0.reason == .verificationFailed })
        #expect(result["subject"] as? String == "colors")
        for name in ["guess", "spot", "sealed_guess", "sealed_spot"] { #expect(result[name] == nil) }
        row["sealed_spot"] = try wire("consensio_spot", "041", bytes: 3, gated: true)
        #expect(throws: DataExportServiceError.integrity) {
            try reader.readable(row, table: "consensio_rounds") { _ in }
        }
    }

    @Test func anOwnerOnlySessionKeepsMyGuessWithoutOpeningTheOtherPlayersSpot() throws {
        let me = fixture.pair.alice
        fixture.encryption.install(EncryptionSession(
            identity: .init(userID: me.id, deviceID: me.device, coupleID: nil, partnerID: nil, epochID: nil),
            archiveID: me.archive, archiveKey: me.key, signingKey: me.signing,
            archives: [me.archive: me.key], epochs: [:], signers: [me.device: me.signer]
        ))
        var row: Row = [
            "id": round, "couple_id": fixture.pair.couple.encryptionID,
            "placer_user_id": partner, "guesser_user_id": fixture.userID,
            "content_revision": revision, "guess_revision": revision, "guessed_at": "2026-01-01T00:00:00.123Z",
            "sealed_guess": try wire("consensio_guess", "039", bytes: 3),
            "sealed_spot": try wire("consensio_spot", "041", bytes: 3, other: true, gated: true)
        ]
        let reader = try fixture.reader(workspace: DataExportWorkspace())
        var missing: [String] = []
        let result = try reader.readable(row, table: "consensio_rounds") { missing.append($0.field) }
        #expect(missing == ["spot"])
        #expect(result["guess"] as? Int == 39)
        #expect(result["spot"] == nil && result["sealed_spot"] == nil)
        row["content_revision"] = UUID().encryptionID
        #expect(throws: DataExportServiceError.integrity) {
            try reader.readable(row, table: "consensio_rounds") { _ in }
        }
    }

    @Test func photoLocationStaysWithSenderAfterAGuess() throws {
        let table = "guess_my_spot_rounds"
        let guessed = #"{"latitude":2,"longitude":5}"#
        let spot = #"{"latitude":3,"longitude":4,"place_city":"Oslo","taken_on":"2026-12-07"}"#
        var row: Row = [
            "id": round, "couple_id": fixture.pair.couple.encryptionID,
            "sender_user_id": fixture.userID, "guesser_user_id": partner, "spot_revision": revision,
            "guessed_at": "2026-01-01T00:00:00.123Z", "guess_revision": revision,
            "sealed_guess": try wire("guess_spot_guess", guessed, bytes: 64, other: true),
            "sealed_spot": try wire("guess_spot", spot, bytes: 1_024, gated: true)
        ]
        let result = try open(table, row)
        #expect(result["place_city"] as? String == "Oslo")
        #expect(result["spot_longitude"] as? Int == 4)
        #expect(result["guess_longitude"] as? Int == 5)
        row["sender_user_id"] = partner
        row["guesser_user_id"] = fixture.userID
        row["sealed_guess"] = try wire("guess_spot_guess", guessed, bytes: 64)
        row["sealed_spot"] = try wire("guess_spot", spot, bytes: 1_024, other: true, gated: true)
        #expect(throws: DataExportServiceError.integrity) { try open(table, row) }
        row["sealed_spot"] = nil
        row["spot_revision"] = nil
        let partnerView = try open(table, row)
        #expect(partnerView["guess_longitude"] as? Int == 5)
        #expect(partnerView["spot_longitude"] == nil)
    }

    @Test(arguments: ["piccante_games", "piccante_results"])
    func piccanteNeverExportsOpeningsOrRawSalt(table: String) throws {
        let object = round + ":3"
        let fields: Row = [
            "revision": revision,
            "chili": try wire("piccante_chili", "\u{4}1234567890123456", bytes: 17, gated: true, object: object),
            "note": try wire("piccante_note", "Vær så god", bytes: 240, gated: true, object: object)
        ]
        var state: Row = [
            "size": 3, "game_number": 3, "sniffs": [], "sealed": true,
            "chilis": [["user_id": fixture.userID, "sealed": fields]]
        ]
        var row: Row = ["game_number": 3, "couple_id": fixture.pair.couple.encryptionID]
        row[table == "piccante_games" ? "id" : "game_id"] = round
        row["state"] = state
        let output = try open(table, row)
        let box = try #require(output["state"] as? Row)
        let hides = try #require(box["chilis"] as? [Row])
        let mine = try #require(hides.first)
        #expect(mine["tile"] as? Int == 4)
        #expect(mine["note"] as? String == "Vær så god")
        #expect(mine["sealed"] == nil)
        #expect(Set(mine.keys) == ["user_id", "tile", "note"])
        state["chilis"] = [["user_id": partner, "sealed": fields]]
        row["state"] = state
        #expect(throws: DataExportServiceError.integrity) { try open(table, row) }
    }

    @Test func interruptedPiccanteChoicesAreReadableOnlyToTheirAuthor() throws {
        let table = "piccante_retired_hides"
        let object = round + ":8"
        var row: Row = [
            "user_id": fixture.userID, "game_number": 8, "game_id": round, "size": 3,
            "couple_id": fixture.pair.couple.encryptionID, "revision": revision
        ]
        let binding = ContentBinding("piccante_interrupted", object: object, revision: revision, audience: .personal)
        let json = #"{"tile":3,"note":"Bare meg 🫐"}"#
        let data = Data(json.utf8) + Data(repeating: 32, count: 512 - json.utf8.count)
        row["sealed_choice"] = try fixture.encryption.sealImported(data, for: binding)
        let earlier = try open(table, row)
        #expect(earlier["tile"] as? Int == 3)
        #expect(earlier["note"] as? String == "Bare meg 🫐")
        #expect(earlier["sealed_choice"] == nil)
        row["sealed_chili"] = try wire(
            "piccante_chili", "\u{4}1234567890123456", bytes: 17, gated: true, object: object
        )
        row["sealed_note"] = try wire("piccante_note", "Min tur", bytes: 240, gated: true, object: object)
        #expect(throws: DataExportServiceError.integrity) { try open(table, row) }
        row["sealed_choice"] = nil
        let recent = try open(table, row)
        #expect(recent["tile"] as? Int == 4)
        #expect(recent["note"] as? String == "Min tur")
        #expect(recent["sealed_chili"] == nil)
        #expect(recent["sealed_note"] == nil)
        row["user_id"] = partner
        #expect(throws: DataExportServiceError.integrity) { try open(table, row) }
        row["user_id"] = fixture.userID
        row["game_number"] = 9
        #expect(throws: DataExportServiceError.integrity) { try open(table, row) }
    }
}
