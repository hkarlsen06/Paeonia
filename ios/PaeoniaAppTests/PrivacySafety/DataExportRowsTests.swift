import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

nonisolated struct DataExportRowsTests {
    typealias Row = DataExportFixture.Row

    private func reveal(_ source: Row, table: String, fixture: DataExportFixture) throws -> Row {
        let workspace = try DataExportWorkspace()
        return try fixture.reader(workspace: workspace).readable(source, table: table) { name in
            Issue.record("Unexpected unavailable field \(name)")
        }
    }

    @Test func rejectsWrongAuthorRevisionRoleCoupleAndMediaDescriptorAsNote() throws {
        let fixture = DataExportFixture()
        var note = try fixture.note()
        for key in ["user_id", "couple_id", "text_revision"] {
            var wrong = note
            wrong[key] = UUID().encryptionID
            #expect(throws: DataExportServiceError.integrity) {
                try reveal(wrong, table: "couple_notes", fixture: fixture)
            }
        }
        for kind in ["story_caption", "media_description", "media_thread_media", "daily_text"] {
            let binding = ContentBinding(kind, object: fixture.userID, revision: fixture.revision.encryptionID)
            note["text"] = try fixture.encryption.sealEphemeral(Data("fake key".utf8), for: binding)
            #expect(throws: DataExportServiceError.integrity) {
                try reveal(note, table: "couple_notes", fixture: fixture)
            }
        }
        let gated = ContentBinding(
            "note", object: fixture.userID, revision: fixture.revision.encryptionID, audience: .gated
        )
        note["text"] = try fixture.encryption.sealEphemeral(Data(fixture.marker.utf8), for: gated)
        #expect(throws: DataExportServiceError.integrity) { try reveal(note, table: "couple_notes", fixture: fixture) }
    }

    @Test func authoredChatAndReactionsUseDistinctSignedObjects() throws {
        let fixture = DataExportFixture()
        let id = UUID().encryptionID
        let revision = fixture.revision.encryptionID
        let message = ContentBinding("thread_body", object: id, revision: revision)
        let reaction = ContentBinding("reaction", object: "thread_message:" + id, revision: revision)
        var row: Row = [
            "id": id, "sender_user_id": fixture.userID, "couple_id": fixture.pair.couple.encryptionID,
            "sealed_body": try fixture.encryption.sealEphemeral(Data(fixture.marker.utf8), for: message),
            "body_revision": revision
        ]
        let opened = try reveal(row, table: "thread_messages", fixture: fixture)
        #expect(opened["body"] as? String == fixture.marker)
        #expect(opened["sealed_body"] == nil)
        row["body"] = "legacy override"
        #expect(throws: DataExportServiceError.integrity) {
            try reveal(row, table: "thread_messages", fixture: fixture)
        }
        var emoji: Row = [
            "user_id": fixture.userID, "couple_id": fixture.pair.couple.encryptionID,
            "target_kind": "thread_message", "target_id": id, "emoji_revision": revision,
            "emoji": try fixture.encryption.sealEphemeral(Data("🙂".utf8), for: reaction)
        ]
        let result = try reveal(emoji, table: "reactions", fixture: fixture)
        #expect(result["emoji"] as? String == "🙂")
        emoji["target_kind"] = "daily_answer"
        #expect(throws: DataExportServiceError.integrity) { try reveal(emoji, table: "reactions", fixture: fixture) }
    }

    @Test func dailyAnswerUsesQuestionIdentityForATopic() throws {
        let fixture = DataExportFixture()
        let id = UUID().encryptionID
        let topic = UUID().encryptionID
        let revision = fixture.revision.encryptionID
        var row: Row = [
            "id": id, "user_id": fixture.userID, "answer_revision": revision,
            "instance_id": UUID().encryptionID, "answer_topic_id": topic
        ]
        for (field, kind, text) in [
            ("sealed_text", "daily_text", fixture.marker),
            ("sealed_partner_choice", "daily_partner", fixture.userID),
            ("sealed_option_choice", "daily_option", "a")
        ] {
            let binding = ContentBinding(kind, object: id + ":" + topic, revision: revision, audience: .gated)
            row[field] = try fixture.encryption.sealEphemeral(Data(text.utf8), for: binding)
        }
        let values = try reveal(row, table: "daily_question_answers", fixture: fixture)
        #expect(values["text"] as? String == fixture.marker)
        #expect(values["selected_user_id"] as? String == fixture.userID)
        #expect(values["option"] as? String == "a")
        #expect(values["answer_revision"] == nil)
        row["answer_topic_id"] = nil
        #expect(throws: DataExportServiceError.integrity) {
            try reveal(row, table: "daily_question_answers", fixture: fixture)
        }
        // Readable words with no sealed column are the service's, never the person's answer.
        let planted: Row = ["id": id, "user_id": fixture.userID, "instance_id": topic, "text": fixture.marker]
        #expect(throws: DataExportServiceError.integrity) {
            try reveal(planted, table: "daily_question_answers", fixture: fixture)
        }
    }

    @Test func letterTemplatePaddingAndFirstDayPersonalData() throws {
        let fixture = DataExportFixture()
        let id = UUID().encryptionID
        let revision = fixture.revision.encryptionID
        func wire(_ kind: String, value: String, audience: ContentAudience = .gated) throws -> String {
            let binding = ContentBinding(kind, object: id, revision: revision, audience: audience)
            return try fixture.encryption.sealEphemeral(Data(value.utf8), for: binding)
        }
        let letter: Row = [
            "id": id, "author_user_id": fixture.userID, "couple_id": fixture.pair.couple.encryptionID,
            "content_revision": revision, "body": try wire("letter_body", value: fixture.marker),
            "sealed_template": try wire("letter_template", value: "paper           "),
            "locked_occasion": String(
                try wire("letter_occasion", value: "own:Open when it snows    ", audience: .shared).dropFirst(3)
            )
        ]
        // Every released app runs this on the fields it doesn't know, and stops the download if it throws.
        let unknown: Row = ["locked_occasion": try #require(letter["locked_occasion"])]
        try fixture.reader(workspace: DataExportWorkspace()).rejectUnknownEnvelopes(unknown)
        let opened = try reveal(letter, table: "letters", fixture: fixture)
        #expect(opened["body"] as? String == fixture.marker)
        #expect(opened["template_key"] as? String == "paper")
        #expect(opened["sealed_template"] == nil)
        #expect(opened["occasion"] as? String == "Open when it snows")
        #expect(opened["locked_occasion"] == nil)
        let planted: Row = ["id": id, "author_user_id": fixture.userID, "occasion": fixture.marker]
        #expect(throws: DataExportServiceError.integrity) { try reveal(planted, table: "letters", fixture: fixture) }
        let answer = try wire("first_day_answer", value: fixture.marker, audience: .personal)
        let draft: Row = [
            "user_id": fixture.userID, "question_version_id": id, "answer_revision": revision,
            "gift_partner_id": "routing", "answer": ["body": answer]
        ]
        let personal = try reveal(draft, table: "first_day_drafts", fixture: fixture)
        #expect((personal["answer"] as? Row)?["body"] as? String == fixture.marker)
        #expect(personal["gift_partner_id"] == nil)
    }

    @Test func activeSharedMemoryAcceptsPartnerTitleButAuthorOnlyNoteRefusesIt() throws {
        let fixture = DataExportFixture()
        let bob = PaeoniaEncryption()
        bob.install(fixture.pair.session(for: fixture.pair.bob))
        let id = UUID().encryptionID
        let revision = fixture.revision.encryptionID
        let title = ContentBinding("memory_title", object: id, revision: revision)
        let location = ContentBinding("memory_place", object: id, revision: revision)
        let note = ContentBinding("memory_note", object: id, revision: revision)
        let memory: Row = [
            "id": id, "couple_id": fixture.pair.couple.encryptionID,
            "title": try bob.sealEphemeral(Data(fixture.marker.utf8), for: title),
            "title_revision": revision, "place_revision": revision,
            "sealed_place": try bob.sealEphemeral(Data(#"{"name":"Tromsø"}"#.utf8), for: location)
        ]
        let opened = try reveal(memory, table: "memories", fixture: fixture)
        #expect(opened["title"] as? String == fixture.marker)
        #expect((opened["place"] as? Row)?["name"] as? String == "Tromsø")
        var replacement = memory
        replacement["sealed_place"] = nil
        replacement["place_revision"] = nil
        replacement["title_object"] = id
        replacement["id"] = revision
        #expect(try reveal(replacement, table: "memories", fixture: fixture)["title"] as? String == fixture.marker)
        replacement["id"] = UUID().encryptionID
        #expect(throws: DataExportServiceError.integrity) {
            try reveal(replacement, table: "memories", fixture: fixture)
        }
        let hidden: Row = [
            "memory_id": id, "user_id": fixture.userID, "body_revision": revision,
            "body": try bob.sealEphemeral(Data(fixture.marker.utf8), for: note)
        ]
        #expect(throws: DataExportServiceError.integrity) {
            try reveal(hidden, table: "memory_notes", fixture: fixture)
        }
    }

    @Test func locationAndStatusUseSignedTimesAndProjectOnlyExpectedValues() throws {
        let fixture = DataExportFixture()
        let start = "2026-01-01T00:00:00.123Z"
        let time = "1767225600123"
        let operation = fixture.revision.encryptionID
        let row: Row = ["couple_id": fixture.pair.couple.encryptionID, "user_id": fixture.userID]
        func wire(_ kind: String, _ revision: String, _ json: String) throws -> String {
            let binding = ContentBinding(kind, object: fixture.userID, revision: revision)
            return try fixture.encryption.sealEphemeral(Data((json + "    ").utf8), for: binding)
        }
        var location = row
        location["client_operation_id"] = operation
        location["captured_at"] = start
        location["sealed_fix"] = try wire("location_fix", operation + ":" + time, #"{"latitude":60,"longitude":11}"#)
        let fix = try reveal(location, table: "latest_partner_locations", fixture: fixture)
        #expect(fix["latitude"] as? Int == 60)
        #expect(fix["longitude"] as? Int == 11)
        var status = row
        status["sealed_talk"] = [
            "set_at": start, "quiet_through": start,
            "value": try wire("member_talk", time + ":" + time, #"{"busy":false,"source":"manual"}"#)
        ]
        status["sealed_battery"] = [
            "reported_at": start, "device": "phone",
            "value": try wire("member_battery", time + ":phone", #"{"level":50,"charging":true}"#)
        ]
        let state = try reveal(status, table: "member_status", fixture: fixture)
        #expect((state["battery"] as? Row)?["level"] as? Int == 50)
        #expect((state["talk_status"] as? Row)?["busy"] as? Bool == false)
        #expect((state["talk_status"] as? Row)?["quiet_through"] == nil)
        status["sealed_talk"] = [
            "set_at": start, "quiet_through": "2026-01-01T00:00:00.124Z",
            "value": try wire("member_talk", time + ":" + time, #"{"busy":false,"source":"manual"}"#)
        ]
        #expect(throws: DataExportServiceError.integrity) {
            try reveal(status, table: "member_status", fixture: fixture)
        }
        location["captured_at"] = "2026-01-01T00:00:00.124Z"
        #expect(throws: DataExportServiceError.integrity) {
            try reveal(location, table: "latest_partner_locations", fixture: fixture)
        }
    }
}
