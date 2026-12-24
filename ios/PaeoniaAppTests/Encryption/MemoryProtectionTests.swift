import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// Alice writes through `MemoryProtection.protect`, the test plays the server by copying the
/// arguments into the row shape the backend returns, and Bob reads through `reveal`.
struct MemoryProtectionTests {
    private typealias Row = [String: Any]

    private struct Couple {
        let alice: PaeoniaEncryption
        let bob: PaeoniaEncryption
        let aliceID: UUID
        let bobID: UUID
        let coupleID: String

        init() throws {
            (alice, bob) = try EncryptionFixture.makePair()
            let identity = try alice.requireIdentity()
            aliceID = identity.userID
            bobID = try #require(identity.partnerID)
            coupleID = try #require(identity.coupleID).encryptionID
        }
    }

    private static func protect(_ path: String, _ arguments: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        var arguments = arguments
        try MemoryProtection.protect(path: path, arguments: &arguments, encryption: encryption)
        return arguments
    }

    private static func reveal(_ path: String, _ value: Any, _ encryption: PaeoniaEncryption) throws -> Any {
        var value = value
        try MemoryProtection.reveal(path: path, value: &value, encryption: encryption)
        return value
    }

    private static func wire(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value)
        return try #require(String(data: data, encoding: .utf8))
    }

    private struct Posted {
        let memoryID: String
        let operation: String
        let args: Row
    }

    private func createdMemory(_ couple: Couple, marker: String) throws -> Posted {
        let memoryID = UUID().encryptionID
        let operation = UUID().encryptionID
        let args = try Self.protect("memories:create_memory", [
            "p_memory_id": memoryID, "p_client_operation_id": operation, "p_memory_date": "2026-06-01",
            "p_title": "  title-\(marker)  ", "p_note_body": "note-\(marker)",
            "p_place": ["name": "place-\(marker)", "latitude": 59.91, "longitude": 10.75,
                        "city": "Oslo", "country_code": "NO"],
        ], couple.alice)
        return Posted(memoryID: memoryID, operation: operation, args: args)
    }

    private func memoryRow(_ couple: Couple, _ memory: Posted) throws -> Row {
        [
            "memory_id": memory.memoryID, "couple_id": couple.coupleID,
            "title": try #require(memory.args["p_title"]), "title_revision": memory.operation, "title_object": NSNull(),
            "place": NSNull(), "sealed_place": try #require(memory.args["p_place"]), "place_revision": memory.operation,
            "own_note_body": NSNull(),
            "partner_note_body": try #require(memory.args["p_note_body"]),
            "partner_note_body_revision": memory.operation,
            "partner_note_user_id": couple.aliceID.encryptionID, "memory_media_states": [Row](),
        ]
    }

    @Test func aMemorySealsEveryPrivateFieldAndThePartnerOpensItForTheSameRow() throws {
        let couple = try Couple()
        let marker = UUID().uuidString
        let memory = try createdMemory(couple, marker: marker)
        #expect(try !Self.wire(memory.args).contains(marker))
        #expect(try Self.protect("memories:create_memory", [
            "p_memory_id": memory.memoryID, "p_client_operation_id": memory.operation, "p_memory_date": "2026-06-01",
            "p_title": "title-\(marker)", "p_note_body": "note-\(marker)",
            "p_place": ["name": "place-\(marker)", "latitude": 59.91, "longitude": 10.75,
                        "city": "Oslo", "country_code": "NO"],
        ], couple.alice)["p_title"] as? String == memory.args["p_title"] as? String)

        let row = try memoryRow(couple, memory)
        let opened = try #require(Self.reveal("memories:get_memories", [row], couple.bob) as? [Row])
        #expect(opened[0]["title"] as? String == "title-\(marker)")
        #expect(opened[0]["partner_note_body"] as? String == "note-\(marker)")
        let place = try #require(opened[0]["place"] as? Row)
        #expect(place["name"] as? String == "place-\(marker)")
        #expect(place["latitude"] as? Double == 59.91)
        #expect(opened[0]["sealed_place"] == nil && opened[0]["title_revision"] == nil)
    }

    @Test func aCallPhotoTitleCanOnlyMoveToItsOwnCreationOperation() throws {
        let couple = try Couple()
        let memory = try createdMemory(couple, marker: "call")
        var row = try memoryRow(couple, memory)
        for key in ["sealed_place", "place_revision", "partner_note_body_revision", "partner_note_user_id"] {
            row[key] = nil
        }
        row["partner_note_body"] = NSNull()
        row["title_object"] = memory.memoryID
        row["memory_id"] = memory.operation
        let opened = try Self.reveal("memories:get_memories", [row], couple.bob) as? [Row]
        #expect(opened?.first?["title"] as? String == "title-call")
        row["memory_id"] = UUID().encryptionID
        #expect(throws: ContentProtectionError.wrongContext) {
            try Self.reveal("memories:get_memories", [row], couple.bob)
        }
    }

    @Test func aMemoryRefusesPlaintextAnotherRowAnotherRevisionAndTheWrongNoteAuthor() throws {
        let couple = try Couple()
        let memory = try createdMemory(couple, marker: "x")
        let row = try memoryRow(couple, memory)
        var changes: [Row] = [
            ["title": "readable title"],
            ["memory_id": UUID().encryptionID],
            ["title_revision": UUID().encryptionID],
            ["title_object": UUID().encryptionID],
            ["partner_note_user_id": couple.bobID.encryptionID],
            ["partner_note_body_revision": UUID().encryptionID],
            ["place_revision": UUID().encryptionID],
            ["sealed_place": try #require(memory.args["p_title"])],
            ["couple_id": UUID().encryptionID],
        ]
        let other = try Self.protect("memories:create_memory", [
            "p_memory_id": UUID().encryptionID, "p_client_operation_id": memory.operation, "p_title": "x",
        ], couple.alice)
        changes.append(["title": try #require(other["p_title"])])
        for change in changes {
            let changed = row.merging(change) { $1 }
            #expect(throws: (any Error).self) { try Self.reveal("memories:get_memories", [changed], couple.bob) }
        }
        let stranger = try EncryptionFixture.makePair().alice
        #expect(throws: (any Error).self) { try Self.reveal("memories:get_memories", [row], stranger) }
        #expect(throws: (any Error).self) {
            try Self.protect("memories:create_memory", [
                "p_memory_id": memory.memoryID, "p_client_operation_id": memory.operation, "p_title": " "
            ], couple.alice)
        }
        couple.bob.lock()
        #expect(throws: ContentProtectionError.locked) { try Self.reveal("memories:get_memories", [row], couple.bob) }
    }

    @Test func editsNotesDescriptionsAndLookBackOpenOnlyForTheirOwnBinding() throws {
        let couple = try Couple()
        let memoryID = UUID().encryptionID
        let assetID = UUID().encryptionID
        let edit = UUID().encryptionID
        let update = try Self.protect("memories:update_memory", [
            "p_memory_id": memoryID, "p_client_operation_id": edit, "p_title": "Edited",
            "p_photo_descriptions": [
                ["media_asset_id": assetID, "text": "A dog on a dock"],
                ["media_asset_id": UUID().encryptionID, "text": " "]
            ],
        ], couple.bob)
        let descriptions = try #require(update["p_photo_descriptions"] as? [Row])
        #expect((descriptions[1]["text"] as? String)?.isEmpty == true)
        let note = try Self.protect("memories:upsert_memory_note", [
            "p_memory_id": memoryID, "p_client_operation_id": edit, "p_body": "Own words",
        ], couple.alice)
        let title = try #require(update["p_title"] as? String)
        let state: Row = [
            "memory_media_id": UUID().encryptionID, "media_asset_id": assetID,
            "owner_user_id": couple.bobID.encryptionID, "accessibility_text": try #require(descriptions[0]["text"]),
        ]
        let row: Row = [
            "memory_id": memoryID, "couple_id": couple.coupleID, "title": title, "title_revision": edit,
            "place": NSNull(), "own_note_body": try #require(note["p_body"]), "own_note_body_revision": edit,
            "partner_note_body": NSNull(), "memory_media_states": [state],
        ]
        let opened = try #require(Self.reveal("memories:get_memories", [row], couple.alice) as? [Row])
        #expect(opened[0]["title"] as? String == "Edited")
        #expect(opened[0]["own_note_body"] as? String == "Own words")
        #expect(opened[0]["own_note_body_revision"] as? String == edit)
        let states = try #require(opened[0]["memory_media_states"] as? [Row])
        #expect(states[0]["accessibility_text"] as? String == "A dog on a dock")
        var moved = state
        moved["media_asset_id"] = UUID().encryptionID
        #expect(throws: (any Error).self) {
            try Self.reveal("memories:get_memories", [row.merging(["memory_media_states": [moved]]) { $1 }],
                            couple.alice)
        }
        // Bob's own note opened by Bob only verifies against Bob as author.
        #expect(throws: (any Error).self) { try Self.reveal("memories:get_memories", [row], couple.bob) }

        try checkPreviews(couple, memoryID: memoryID, title: title, edit: edit)
    }

    private func checkPreviews(_ couple: Couple, memoryID: String, title: String, edit: String) throws {
        let item: Row = ["kind": "memory", "memory": ["memory_id": memoryID, "title": title, "title_revision": edit]]
        let payload = ["item": item, "ends_at": "x"] as Row
        let page = try #require(Self.reveal("lookBack:get_look_back", payload, couple.alice) as? Row)
        #expect(((page["item"] as? Row)?["memory"] as? Row)?["title"] as? String == "Edited")
        #expect(try Self.reveal("lookBack:get_look_back", ["item": NSNull(), "ends_at": "x"], couple.alice) is Row)
        let moments = try #require(Self.reveal("recap:get_recap_moments", [item], couple.alice) as? [Row])
        #expect((moments[0]["memory"] as? Row)?["title"] as? String == "Edited")
        let plain: Row = ["kind": "memory", "memory": ["memory_id": memoryID, "title": "Edited"]]
        #expect(throws: (any Error).self) { try Self.reveal("recap:get_recap_moments", [plain], couple.alice) }
    }

}

extension MemoryProtectionTests {
    @Test func plansSealTitlesAndPlacesAndKeepTheirSchedule() throws {
        let couple = try Couple()
        let countdownID = UUID().encryptionID
        let operation = UUID().encryptionID
        let countdown = try Self.protect("countdowns:save_countdown", [
            "p_countdown_id": countdownID, "p_client_operation_id": operation, "p_title": "Trip to Bergen",
            "p_target_date": "2027-01-01",
        ], couple.alice)
        #expect(countdown["p_target_date"] as? String == "2027-01-01")
        let title = try #require(countdown["p_title"] as? String)
        let dates = try #require(Self.reveal("countdowns:get_countdowns", [
            "couple_id": couple.coupleID, "birthdays": [Row](),
            "countdowns": [["id": countdownID, "title": title, "title_revision": operation]],
        ], couple.bob) as? Row)
        #expect(((dates["countdowns"] as? [Row])?[0])?["title"] as? String == "Trip to Bergen")
        #expect(throws: (any Error).self) {
            try Self.reveal("countdowns:save_countdown", [
                "id": UUID().encryptionID, "title": title, "title_revision": operation
            ], couple.bob)
        }
    }

    @Test func visitsSealPlacesAndBindListItemsToTheirAuthors() throws {
        let couple = try Couple()
        let operation = UUID().encryptionID
        let visitID = UUID().encryptionID
        let visit = try Self.protect("visits:save_visit", [
            "p_visit_id": visitID, "p_client_operation_id": operation,
            "p_place": ["name": "Cabin", "latitude": 61.0, "longitude": 9.0],
        ], couple.alice)
        let datesOnly = try Self.protect("visits:save_visit", [
            "p_visit_id": visitID, "p_client_operation_id": operation, "p_end_date": "2027-01-02"
        ], couple.alice)
        #expect(datesOnly["p_place"] == nil)
        let itemID = UUID().encryptionID
        let add = try Self.protect("visits:save_together_item", [
            "p_item_id": itemID, "p_client_operation_id": operation, "p_title": "Swim"
        ], couple.alice)
        let tick = try Self.protect("visits:set_together_item_done", [
            "p_item_id": itemID, "p_client_operation_id": UUID().encryptionID, "p_title": "Swim", "p_done": true
        ], couple.alice)
        let name = try #require(add["p_title"] as? String)
        let checkedName = try #require(tick["p_title"] as? String)
        #expect(name != checkedName)
        #expect(try couple.alice.inspect(name).binding == couple.alice.inspect(checkedName).binding)
        let sealedPlace = try #require(visit["p_place"] as? String)
        let page = try #require(Self.reveal("visits:get_visits", [
            "couple_id": couple.coupleID,
            "visits": [["id": visitID, "place": NSNull(), "sealed_place": sealedPlace,
                        "place_revision": operation]],
            "items": [["id": itemID, "title": name, "added_by_user_id": couple.aliceID.encryptionID]],
        ], couple.bob) as? Row)
        #expect((((page["visits"] as? [Row])?[0])?["place"] as? Row)?["name"] as? String == "Cabin")
        // Hiding the photo prompt answers with the whole visit, which replaces the saved one.
        let dismissed = try #require(Self.reveal("visits:dismiss_visit_memory_prompt", [
            "id": visitID, "place": NSNull(), "sealed_place": sealedPlace, "place_revision": operation
        ] as Row, couple.bob) as? Row)
        #expect((dismissed["place"] as? Row)?["name"] as? String == "Cabin")
        #expect(((page["items"] as? [Row])?[0])?["title"] as? String == "Swim")
        #expect(throws: (any Error).self) {
            try Self.reveal("visits:save_together_item", [
                "id": itemID, "title": name, "added_by_user_id": couple.bobID.encryptionID
            ], couple.bob)
        }
    }

    @Test func callPlanTitlesBelongToTheStarter() throws {
        let couple = try Couple()
        let planID = UUID().encryptionID
        let plan = try Self.protect("callPlans:save_call_plan", [
            "p_plan_id": planID, "p_title": "Sunday call", "p_local_time": "20:00"
        ], couple.alice)
        let revision = try #require(plan["p_title_revision"] as? String)
        #expect(plan["p_local_time"] as? String == "20:00")
        let view: Row = [
            "plan_id": planID, "title": try #require(plan["p_title"]), "title_revision": revision, "saved_by_me": false
        ]
        let plans = try #require(Self.reveal("callPlans:get_call_plans", ["plans": [view]], couple.bob) as? Row)
        #expect(((plans["plans"] as? [Row])?[0])?["title"] as? String == "Sunday call")
        #expect(throws: (any Error).self) {
            try Self.reveal("callPlans:skip_call_plan", view.merging(["saved_by_me": true]) { $1 }, couple.bob)
        }
        let untitled = try Self.protect("callPlans:save_call_plan", [
            "p_plan_id": planID, "p_title": "  "
        ], couple.alice)
        #expect(untitled["p_title"] is NSNull && untitled["p_title_revision"] == nil)
    }
}
