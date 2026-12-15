import Foundation
import Testing
@testable import PaeoniaApp

struct LegacyImportTests {
    private typealias Field = LegacyImportPage.Field
    private let stamp = String(repeating: "8", count: 64)

    private func page(_ source: String, _ fields: [Field]) -> LegacyImportPage {
        LegacyImportPage(source: source, done: false, stamp: stamp, fields: fields, converted: 0, unavailable: 0)
    }

    private func text(
        _ kind: String, _ audience: ContentAudience, _ value: String, object: String? = nil, encoding: String? = nil
    ) -> Field {
        Field(
            kind: kind, object: object ?? UUID().encryptionID, revision: UUID().encryptionID,
            audience: audience, value: value, encoding: encoding
        )
    }

    @Test func anInterruptedHideCanOnlyBeImportedAsPersonalHistory() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let owner = try alice.requireIdentity()
        let object = UUID().encryptionID + ":7"
        let source = "piccante_retired_hides"
        let value = #"{"tile":2,"note":"Unfinished"}"#.padding(toLength: 512, withPad: " ", startingAt: 0)
        let field = text("piccante_interrupted", .personal, value, object: object)
        let signed = try page(source, [field]).replacements(for: owner, using: alice)
        let wire = try #require(signed.first)
        let header = try alice.inspect(wire)
        #expect(header.couple == nil && header.binding.audience == .personal && header.imported)
        #expect(try alice.openForExport(wire, requester: owner.userID) == Data(value.utf8))
        #expect(throws: (any Error).self) { try bob.openText(wire, for: header.binding) }
        for audience in [ContentAudience.gated, .shared] {
            let misdirected = text(field.kind, audience, value, object: object)
            #expect(throws: (any Error).self) {
                try page(source, [misdirected]).replacements(for: owner, using: alice)
            }
        }
        #expect(throws: (any Error).self) {
            try page("piccante_results", [field]).replacements(for: owner, using: alice)
        }
    }

    @Test func ownerAndRecipientVerifyTheOriginalBytesAndAuthenticatedProvenance() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let identity = try alice.requireIdentity()
        let field = text("thread_body", .shared, "earlier-private-\(UUID())")
        let signed = try page("thread_messages", [field]).replacements(for: identity, using: alice)
        let wire = try #require(signed.first)
        let header = try bob.inspect(wire)
        #expect(header.imported)
        #expect(!wire.contains(field.value))
        let binding = ContentBinding("thread_body", object: field.object, revision: field.revision)
        #expect(try bob.openText(wire, for: binding, author: identity.userID) == field.value)
        #expect(try alice.openForExport(wire, requester: identity.userID) == Data(field.value.utf8))
        let relabeled = wire.replacingOccurrences(of: "p1.is.", with: "p1.s.")
        #expect(throws: ContentProtectionError.invalidSignature) {
            try bob.openText(relabeled, for: binding, author: identity.userID)
        }
        let retry = try page("thread_messages", [field]).replacements(for: identity, using: alice)
        #expect(signed != retry)
    }

    @Test func aPersonalImportStaysPrivateAndAReleasedLetterUsesItsOwnWrappingKey() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let identity = try alice.requireIdentity()
        let field = text("profile_name", .personal, "Test", object: identity.userID.encryptionID)
        let profile = try page("profiles", [field]).replacements(for: identity, using: alice)
        let wire = try #require(profile.first)
        let header = try alice.inspect(wire)
        #expect(header.couple == nil)
        #expect(try alice.openText(wire, for: header.binding) == "Test")
        #expect(throws: (any Error).self) { try bob.openText(wire, for: header.binding) }
        let letter = text("letter_body", .gated, "a sealed letter")
        let mail = try page("letters", [letter]).replacements(for: identity, using: alice)
        let released = try #require(mail.first)
        let envelope = try bob.inspect(released)
        #expect(envelope.imported)
        #expect(envelope.binding.audience == .gated)
        #expect(try bob.openText(released, for: envelope.binding, author: identity.userID) == letter.value)
    }

    @Test func aServerPageCannotMakeThisPhoneSignAnotherOwnersDataOrALiveCommand() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let owner = try alice.requireIdentity()
        let stranger = try bob.requireIdentity().userID.encryptionID
        let note = text("note", .shared, "old", object: owner.userID.encryptionID)
        for candidate in [
            page("couple_notes", [note, note]),
            page("couple_notes", [text("note", .shared, "old", object: stranger)]),
            page("profiles", [text("profile_name", .personal, "Test", object: stranger)]),
            page("letters", [text("letter_body", .shared, "changes audience")]),
            page("profiles", [text("thread_body", .shared, "wrong table")]),
            page("letters", [text("letter_body", .gated, "x", encoding: "base64")]),
            page("thread_messages", [text("thread_body", .shared, String(repeating: "🌸", count: 4_001))]),
            page("thread_messages", [text("thread_body", .shared, "p1.is.fake")]),
            page("thread_messages", [text("call_signal", .shared, "invalid")]),
            page("thread_messages", [text("location_consent", .shared, "invalid")]),
            page("unknown", [])
        ] {
            #expect(throws: (any Error).self) { try candidate.replacements(for: owner, using: alice) }
        }
        let next = page("couple_notes", [note])
        #expect(throws: ContentProtectionError.revoked) { try next.replacements(for: owner, using: bob) }
        alice.lock()
        #expect(throws: ContentProtectionError.locked) { try next.replacements(for: owner, using: alice) }
    }

    @Test func previouslyFinishedGamesKeepTheirAuthorsAndReleaseRules() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let id = try alice.requireIdentity()
        let salt = Data((0...16).map(UInt8.init))
        let tile = text("piccante_chili", .gated, salt.base64EncodedString(), encoding: "base64")
        let stake = text("board_stake", .shared, "Board winner")
        let mark = text(
            "board_mark", .shared, salt.base64EncodedString(), object: id.userID.encryptionID, encoding: "base64"
        )
        for (table, field, data) in [
            ("piccante_games", tile, salt), ("piccante_results", tile, salt),
            ("board_games", stake, Data(stake.value.utf8)), ("board_game_history", stake, Data(stake.value.utf8)),
            ("board_game_marks", mark, salt)
        ] {
            let wires = try page(table, [field]).replacements(for: id, using: alice)
            let wire = try #require(wires.first)
            let header = try bob.inspect(wire)
            #expect(header.imported)
            #expect(header.binding.audience == field.audience)
            #expect(try bob.open(wire, for: header.binding, author: id.userID) == data)
        }
        for bad in [
            page("board_game_marks", [text("board_mark", .shared, salt.base64EncodedString(), encoding: "base64")]),
            page("piccante_games", [text("piccante_chili", .shared, salt.base64EncodedString(), encoding: "base64")]),
            page("piccante_results", [text("piccante_chili", .gated, "YQ==", encoding: "base64")]),
            page("board_games", [mark]), page("mind_meld_words", [text("mind_meld_word", .shared, "apple")])
        ] {
            #expect(throws: (any Error).self) { try bad.replacements(for: id, using: alice) }
        }
    }
}
