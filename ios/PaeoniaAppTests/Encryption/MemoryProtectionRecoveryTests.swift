import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct MemoryProtectionRecoveryTests {
    typealias Row = MemoryProtection.Row

    /// The new phone knows the historical signing certificates but starts without the old keys.
    struct History {
        let pair = EncryptionFixture.Pair()
        let earlier = PaeoniaEncryption.inMemory()
        let current = PaeoniaEncryption.inMemory()
        let phone = EncryptionFixture.Member()
        let object = UUID()
        let revision = UUID()
        let epoch = UUID()
        let shared = SymmetricKey(size: .bits256)

        init() {
            earlier.install(pair.session(for: pair.alice))
            current.install(session())
        }

        func session(trustingAuthor: Bool = true) -> EncryptionSession {
            var known = pair.session(for: pair.bob).signers
            if !trustingAuthor { known[pair.alice.device] = nil }
            known[phone.device] = VerifiedSigner(
                author: pair.bob.id, archive: phone.archive, key: phone.signing.publicKey
            )
            return EncryptionSession(
                identity: EncryptionIdentity(
                    userID: pair.bob.id, deviceID: phone.device, coupleID: pair.couple,
                    partnerID: pair.alice.id, epochID: epoch
                ),
                archiveID: phone.archive, archiveKey: phone.key, signingKey: phone.signing,
                archives: [phone.archive: phone.key], epochs: [epoch: shared], signers: known
            )
        }

        func seal(_ name: String, using service: PaeoniaEncryption? = nil) throws -> String {
            try (service ?? earlier).sealText("private-\(name)", for: ContentBinding(
                name, object: object.encryptionID, revision: revision.encryptionID
            ))
        }

        func memory() throws -> Row {
            var place: Row = ["p_place": ["name": "private-place", "latitude": 12, "longitude": 43]]
            try MemoryProtection.sealPlace(
                &place, "memory_place", object: object, revision: revision, earlier
            )
            let description = try MediaDescriptionProtection.seal(
                "private-caption", object: object, revision: revision, encryption: earlier
            )
            let photo: Row = [
                "media_asset_id": object.encryptionID, "owner_user_id": pair.alice.id.encryptionID,
                "accessibility_text": description
            ]
            return [
                "memory_id": object.encryptionID, "couple_id": pair.couple.encryptionID,
                "title": try seal("memory_title"), "title_revision": revision.encryptionID,
                "partner_note_body": try seal("memory_note"), "partner_note_body_revision": revision.encryptionID,
                "partner_note_user_id": pair.alice.id.encryptionID, "memory_media_states": [photo],
                "sealed_place": try #require(place["p_place"]), "place_revision": revision.encryptionID,
                "media_asset_ids": [object.encryptionID], "memory_media_ids": [UUID().encryptionID],
                "sync_updated_at": "2026-01-01T00:00:00Z"
            ]
        }

        func reveal<T>(_ path: String, _ source: Any, as type: T.Type) throws -> T {
            var result = source
            try MemoryProtection.reveal(path: path, value: &result, encryption: current)
            return try #require(result as? T)
        }

        func read(_ rows: [Row]) throws -> [Row] {
            try reveal("memories:get_memories", rows, as: [Row].self)
        }
    }

    @Test func aMissingFieldKeepsTheCursorWhileLaterMemoriesOpenAndHistoryCanReturn() throws {
        let history = History()
        let old = try history.memory()
        let next = UUID().encryptionID
        let title = try history.current.sealText("today", for: ContentBinding(
            "memory_title", object: next, revision: history.revision.encryptionID
        ))
        let recent: Row = [
            "memory_id": next, "title": title, "title_revision": history.revision.encryptionID,
            "couple_id": history.pair.couple.encryptionID
        ]
        let rows = try history.read([old, recent])
        #expect(rows.count == 2)
        #expect(rows.first?["sync_updated_at"] as? String == old["sync_updated_at"] as? String)
        #expect(rows.first?["memory_id"] as? String == history.object.encryptionID)
        #expect(rows.first?["unreadable"] as? Bool == true)
        #expect(rows.last?["title"] as? String == "today")
        let original = history.pair.session(for: history.pair.alice)
        var partial = history.session()
        partial.released[history.pair.epoch] = try original.sharedKey(for: history.pair.epoch)
        history.current.install(partial)
        // Even a single locked photo description keeps the rest out of the editable local snapshot.
        let locked = try history.read([old])[0]
        let data = try JSONSerialization.data(withJSONObject: locked)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("private-") && !json.contains("p1."))
        #expect(locked["title"] is NSNull && locked["place"] is NSNull)
        #expect((locked["media_asset_ids"] as? [String])?.isEmpty == true)
        let photo = try #require((old["memory_media_states"] as? [Row])?.first)
        let caption = try #require(photo["accessibility_text"] as? String)
        let header = try history.earlier.inspect(caption)
        partial.releasedItems[header.encoded.transcriptHash] = try original.wrappingKey(for: header)
        history.current.install(partial)
        let restored = try history.read([old])[0]
        #expect(restored["title"] as? String == "private-memory_title")
        #expect(restored["partner_note_body"] as? String == "private-memory_note")
        #expect(restored["unreadable"] == nil)
    }

    @Test func unavailableTitleNeverExcusesAnInvalidSiblingMarkerContextAuthorOrSigner() throws {
        let history = History()
        let old = try history.memory()
        let photo = try #require((old["memory_media_states"] as? [Row])?.first)
        let second = photo.merging(["media_asset_id": UUID().encryptionID]) { $1 }
        let body = try #require(old["partner_note_body"] as? String)
        var pieces = body.components(separatedBy: ".")
        pieces[pieces.count - 1] = Data(repeating: 1, count: 64).base64EncodedString()
        let changes: [Row] = [
            ["unreadable": true], ["couple_id": UUID().encryptionID], ["place_revision": UUID().encryptionID],
            ["partner_note_user_id": history.pair.bob.id.encryptionID],
            ["own_note_body": body, "own_note_body_revision": history.revision.encryptionID],
            ["partner_note_body": "plaintext"], ["memory_media_states": [photo, second]],
            ["partner_note_body": pieces.joined(separator: ".")],
            ["memory_media_states": [photo, ["accessibility_text": "forged"]]]
        ]
        for change in changes {
            let row = old.merging(change) { $1 }
            #expect(throws: (any Error).self) { try history.read([row]) }
        }
        var plain = old
        plain["sealed_place"] = nil
        plain["place_revision"] = nil
        plain["place"] = ["name": "plaintext", "latitude": 12, "longitude": 43]
        #expect(throws: ContentProtectionError.wrongContext) { try history.read([plain]) }
        history.current.install(history.session(trustingAuthor: false))
        #expect(throws: ContentProtectionError.unverified) { try history.read([old]) }
        history.current.lock()
        #expect(throws: ContentProtectionError.locked) { try history.read([old]) }
    }

    @Test func previewsKeepTheirDateAndDropTheOldPhoto() throws {
        let history = History()
        let memory: Row = [
            "memory_id": history.object.encryptionID, "title": try history.seal("memory_title"),
            "title_revision": history.revision.encryptionID, "photo_media_asset_id": UUID().encryptionID
        ]
        let item: Row = ["kind": "memory", "memory": memory]
        let page: Row = ["item": item, "ends_at": "tomorrow"]
        let lookBack = try history.reveal("lookBack:get_look_back", page, as: Row.self)
        #expect(lookBack["ends_at"] as? String == "tomorrow")
        let lookBackItem = try #require(lookBack["item"] as? Row)
        let next: Row = ["kind": "drawing", "memory": NSNull()]
        let moments = try history.reveal("recap:get_recap_moments", [item, next], as: [Row].self)
        #expect(moments.last?["kind"] as? String == "drawing")
        for preview in [lookBackItem, moments[0]] {
            let opened = try #require(preview["memory"] as? Row)
            #expect((opened["title"] as? String)?.isEmpty == true)
            #expect(opened["photo_media_asset_id"] is NSNull && opened["unreadable"] as? Bool == true)
        }
    }
}

extension MemoryProtectionRecoveryTests {
    @Test func missingCountdownAndCallTitlesKeepSchedulesButOnlyOnReads() throws {
        let history = History()
        let operation = history.revision.encryptionID
        let countdown: Row = [
            "id": history.object.encryptionID, "title_revision": operation,
            "title": try history.seal("countdown_title"), "target_date": "2027-06-30"
        ]
        let call: Row = [
            "plan_id": history.object.encryptionID, "title_revision": operation, "saved_by_me": false,
            "title": try history.seal("call_plan_title"), "local_time": "18:00"
        ]
        let next = UUID().encryptionID
        let fresh = try history.current.sealText("Tomorrow", for: ContentBinding(
            "countdown_title", object: next, revision: operation
        ))
        let other: Row = ["id": next, "title_revision": operation, "title": fresh]
        let dates: Row = ["couple_id": history.pair.couple.encryptionID, "countdowns": [countdown, other]]
        let page = try history.reveal("countdowns:get_countdowns", dates, as: Row.self)
        let rows = try #require(page["countdowns"] as? [Row])
        #expect(rows[0]["unreadable"] as? Bool == true && rows[0]["target_date"] as? String == "2027-06-30")
        #expect(rows[1]["title"] as? String == "Tomorrow")
        let calls = try history.reveal("callPlans:get_call_plans", ["plans": [call]], as: Row.self)
        let result = try #require((calls["plans"] as? [Row])?.first)
        #expect(result["unreadable"] as? Bool == true && result["local_time"] as? String == "18:00")
        let mismatch = call.merging(["saved_by_me": true]) { $1 }
        #expect(throws: ContentProtectionError.wrongContext) {
            try history.reveal("callPlans:get_call_plans", ["plans": [call, mismatch]], as: Row.self)
        }
        #expect(throws: ContentProtectionError.missingKey) {
            try history.reveal("countdowns:save_countdown", countdown, as: Row.self)
        }
        for path in ["callPlans:save_call_plan", "callPlans:skip_call_plan"] {
            #expect(throws: ContentProtectionError.missingKey) { try history.reveal(path, call, as: Row.self) }
        }
    }

    @Test func missingVisitPlaceDoesNotSkipListSignaturesOrAllowMutatingAPlaceholder() throws {
        let history = History()
        let object = history.object.encryptionID
        var args: Row = [
            "p_place": ["name": "private-place", "latitude": 12, "longitude": 20],
            "p_visit_id": object, "p_client_operation_id": history.revision.encryptionID
        ]
        try MemoryProtection.protect(path: "visits:save_visit", arguments: &args, encryption: history.earlier)
        let visit: Row = [
            "id": object, "place": NSNull(), "sealed_place": try #require(args["p_place"]),
            "place_revision": history.revision.encryptionID, "start_date": "2027-06-03"
        ]
        let title = try history.earlier.sealText(
            "private-list", for: ContentBinding("together_item", object: object, revision: object)
        )
        let item: Row = ["id": object, "title": title, "added_by_user_id": history.pair.alice.id.encryptionID]
        var page: Row = ["couple_id": history.pair.couple.encryptionID, "visits": [visit], "items": [item]]
        let result = try history.reveal("visits:get_visits", page, as: Row.self)
        let place = try #require((result["visits"] as? [Row])?.first)
        #expect(place["place"] is NSNull && place["sealed_place"] == nil)
        #expect(place["unreadable"] as? Bool == true && place["start_date"] as? String == "2027-06-03")
        let activity = try #require((result["items"] as? [Row])?.first)
        #expect(activity["unreadable"] as? Bool == true && (activity["title"] as? String)?.isEmpty == true)
        for change: Row in [["added_by_user_id": history.pair.bob.id.encryptionID], ["unreadable": true]] {
            page["items"] = [item, item.merging(change) { $1 }]
            #expect(throws: ContentProtectionError.wrongContext) {
                try history.reveal("visits:get_visits", page, as: Row.self)
            }
        }
        #expect(throws: ContentProtectionError.missingKey) {
            try history.reveal("visits:save_visit", visit, as: Row.self)
        }
        let dismissed = try history.reveal("visits:dismiss_visit_memory_prompt", visit, as: Row.self)
        #expect(dismissed["place"] is NSNull && dismissed["unreadable"] as? Bool == true)
        for path in ["visits:save_together_item", "visits:set_together_item_done"] {
            #expect(throws: ContentProtectionError.missingKey) { try history.reveal(path, item, as: Row.self) }
        }
    }
}
