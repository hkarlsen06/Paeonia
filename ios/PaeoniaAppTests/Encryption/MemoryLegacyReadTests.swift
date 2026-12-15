import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

/// The server withholds a legacy row its import has not reached (`legacy_withheld: true`, private
/// fields cleared). The phone shows it as a row whose key is missing, and only in exactly that shape.
nonisolated struct MemoryLegacyReadTests {
    typealias Row = MemoryProtection.Row
    typealias History = MemoryProtectionRecoveryTests.History

    /// What `withholdLegacyContent` sends, after the same JSON trip the wire makes.
    static func withheld(_ row: Row, null: [String], absent: [String] = [], lists: [String] = []) throws -> Row {
        var output = row
        output["legacy_withheld"] = true
        for key in null where output[key] != nil { output[key] = NSNull() }
        for key in absent { output[key] = nil }
        for key in lists where output[key] != nil { output[key] = [Any]() }
        return try wire(output)
    }

    static func wire(_ row: Row) throws -> Row {
        let data = try JSONSerialization.data(withJSONObject: row)
        return try #require(try JSONSerialization.jsonObject(with: data) as? Row)
    }

    static func json(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        return try #require(String(data: data, encoding: .utf8))
    }

    static func withheldMemory(_ row: Row) throws -> Row {
        try withheld(
            row, null: ["title", "place", "own_note_body", "partner_note_body", "thread_id", "call"],
            absent: ["title_revision", "title_object", "sealed_place", "place_revision",
                     "own_note_body_revision", "partner_note_body_revision"],
            lists: ["memory_media_ids", "media_asset_ids", "memory_media_states"]
        )
    }

    /// The same row with a raw marker value, parsed from JSON so `1` stays a number.
    static func marked(_ row: Row, _ marker: String) throws -> Row {
        var row = row
        row["legacy_withheld"] = nil
        var text = try json(row)
        text.removeLast()
        let data = Data((text + ",\"legacy_withheld\":\(marker)}").utf8)
        return try #require(try JSONSerialization.jsonObject(with: data) as? Row)
    }

    @Test func aWithheldMemoryReadsExactlyLikeAMissingKeyAndKeepsItsPlaceInTheFeed() throws {
        let history = History()
        let old = try history.memory()
        let legacy = try Self.withheldMemory(old)
        let fresh = UUID().encryptionID
        let recent: Row = [
            "memory_id": fresh, "couple_id": history.pair.couple.encryptionID,
            "title_revision": history.revision.encryptionID,
            "title": try history.current.sealText("today", for: ContentBinding(
                "memory_title", object: fresh, revision: history.revision.encryptionID
            )),
        ]
        let rows = try history.read([recent, legacy, old])
        let legacyID = history.object.encryptionID
        #expect(rows.map { $0["memory_id"] as? String } == [fresh, legacyID, legacyID])
        #expect(rows[0]["title"] as? String == "today" && rows[0]["unreadable"] == nil)
        #expect(try Self.json(rows[1]) == Self.json(rows[2]))
        #expect(rows[1]["unreadable"] as? Bool == true && rows[1]["legacy_withheld"] == nil)
        #expect(rows[1]["sync_updated_at"] as? String == "2026-01-01T00:00:00Z")
        #expect(try !Self.json(rows).contains("private-"))
    }

    @Test func aWithheldMemoryIsRefusedUnlessItsMarkerAndEveryPrivateFieldAreCleared() throws {
        let history = History()
        let old = try history.memory()
        let legacy = try Self.withheldMemory(old)
        let photo = try #require((old["memory_media_states"] as? [Row])?.first)
        let changes: [Row] = [
            ["title": "plain"], ["title": try #require(old["title"])],
            ["title_revision": history.revision.encryptionID],
            ["title_object": NSNull()], ["place": ["name": "Cabin", "latitude": 61.0, "longitude": 9.0]],
            ["sealed_place": try #require(old["sealed_place"])], ["partner_note_body": "plain"],
            ["partner_note_body_revision": history.revision.encryptionID], ["thread_id": UUID().encryptionID],
            ["call": ["duration_ms": 1]], ["memory_media_states": [photo]], ["media_asset_ids": [UUID().encryptionID]],
            ["memory_media_ids": NSNull()], ["unreadable": true],
        ]
        for change in changes {
            #expect(throws: ContentProtectionError.wrongContext) {
                try history.read([legacy.merging(change) { $1 }])
            }
        }
        for marker in ["false", "1", "\"true\"", "null", "{}"] {
            #expect(throws: ContentProtectionError.wrongContext) { try history.read([Self.marked(legacy, marker)]) }
        }
        #expect(try history.read([Self.marked(legacy, "true")]).count == 1)
        let stranger = legacy.merging(["couple_id": UUID().encryptionID]) { $1 }
        #expect(throws: ContentProtectionError.wrongContext) { try history.read([stranger]) }
    }

    @Test func aWithheldSiblingNeverExcusesAForeignSignerOrAuthor() throws {
        let history = History()
        let legacy = try Self.withheldMemory(history.memory())
        let outsider = try EncryptionFixture.makePair().alice
        let foreign = UUID().encryptionID
        let forged: Row = [
            "memory_id": foreign, "couple_id": history.pair.couple.encryptionID,
            "title_revision": history.revision.encryptionID,
            "title": try outsider.sealText("forged", for: ContentBinding(
                "memory_title", object: foreign, revision: history.revision.encryptionID
            )),
        ]
        #expect(throws: ContentProtectionError.wrongContext) { try history.read([legacy, forged]) }
        let moved = forged.merging(["title": try history.current.sealText("moved", for: ContentBinding(
            "memory_title", object: UUID().encryptionID, revision: history.revision.encryptionID
        ))]) { $1 }
        #expect(throws: ContentProtectionError.wrongContext) { try history.read([legacy, moved]) }
    }

    @Test func withheldPreviewsMatchMissingKeyPreviewsAndRefuseAPhotoOrTitle() throws {
        let history = History()
        let sealed: Row = [
            "memory_id": history.object.encryptionID, "title": try history.seal("memory_title"),
            "title_revision": history.revision.encryptionID, "photo_media_asset_id": UUID().encryptionID,
        ]
        let legacy = try Self.withheld(
            sealed, null: ["title", "photo_media_asset_id"], absent: ["title_revision", "title_object"]
        )
        let missing = try history.reveal(
            "recap:get_recap_moments", [["kind": "memory", "memory": sealed]], as: [Row].self
        )
        let moments = try history.reveal("recap:get_recap_moments", [
            ["kind": "memory", "memory": legacy], ["kind": "drawing", "memory": NSNull()],
        ], as: [Row].self)
        #expect(moments.count == 2 && moments[1]["kind"] as? String == "drawing")
        #expect(try Self.json(moments[0]) == Self.json(missing[0]))
        let page = try history.reveal("lookBack:get_look_back", [
            "item": ["kind": "memory", "memory": legacy], "ends_at": "tomorrow",
        ], as: Row.self)
        #expect(page["ends_at"] as? String == "tomorrow")
        #expect(try Self.json(try #require(page["item"])) == Self.json(missing[0]))
        for change: Row in [
            ["title": "plain"], ["title": try #require(sealed["title"])], ["photo_media_asset_id": UUID().encryptionID],
            ["title_revision": history.revision.encryptionID], ["title_object": NSNull()], ["unreadable": true],
        ] {
            let item: Row = ["kind": "memory", "memory": legacy.merging(change) { $1 }]
            #expect(throws: ContentProtectionError.wrongContext) {
                try history.reveal("lookBack:get_look_back", ["item": item], as: Row.self)
            }
        }
        let unmarked = legacy.merging(["legacy_withheld": false]) { $1 }
        #expect(throws: ContentProtectionError.wrongContext) {
            try history.reveal("recap:get_recap_moments", [["kind": "memory", "memory": unmarked]], as: [Row].self)
        }
    }
}

// MARK: - Plans

extension MemoryLegacyReadTests {
    @Test func withheldPlansReadLikeMissingKeysBesideTheirSignedSiblings() throws {
        let history = History()
        let operation = history.revision.encryptionID
        let next = UUID().encryptionID
        let countdown: Row = [
            "id": history.object.encryptionID, "title_revision": operation,
            "title": try history.seal("countdown_title"), "target_date": "2027-06-30",
        ]
        let fresh: Row = [
            "id": next, "title_revision": operation, "target_date": "2027-07-01",
            "title": try history.current.sealText("Tomorrow", for: ContentBinding(
                "countdown_title", object: next, revision: operation
            )),
        ]
        let legacy = try Self.withheld(countdown, null: ["title"], absent: ["title_revision"])
        let dates = try history.reveal("countdowns:get_countdowns", [
            "couple_id": history.pair.couple.encryptionID, "birthdays": [Row](),
            "countdowns": [legacy, fresh, countdown],
        ], as: Row.self)
        let rows = try #require(dates["countdowns"] as? [Row])
        #expect(try Self.json(rows[0]) == Self.json(rows[2]))
        #expect(rows[0]["target_date"] as? String == "2027-06-30" && rows[0]["unreadable"] as? Bool == true)
        #expect(rows[1]["title"] as? String == "Tomorrow" && dates["birthdays"] is [Any])

        let call: Row = [
            "plan_id": history.object.encryptionID, "title_revision": operation, "saved_by_me": false,
            "title": try history.seal("call_plan_title"), "local_time": "18:00",
        ]
        let untitled: Row = ["plan_id": next, "title": NSNull(), "saved_by_me": true, "local_time": "19:00"]
        let calls = try history.reveal("callPlans:get_call_plans", [
            "plans": [try Self.withheld(call, null: ["title"], absent: ["title_revision"]), untitled, call],
        ], as: Row.self)
        let plans = try #require(calls["plans"] as? [Row])
        #expect(try Self.json(plans[0]) == Self.json(plans[2]))
        #expect(plans[1]["unreadable"] == nil && plans[1]["title"] is NSNull)
    }

    /// A signed visit and list item beside a raw legacy one of each and its withheld form.
    struct VisitRows {
        let history = History()
        let visit: Row, raw: Row, legacyVisit: Row
        let title: String, item: Row, rawItem: Row, legacyItem: Row

        init() throws {
            let object = history.object.encryptionID
            var args: Row = [
                "p_place": ["name": "private-place", "latitude": 12, "longitude": 20],
                "p_visit_id": object, "p_client_operation_id": history.revision.encryptionID,
            ]
            try MemoryProtection.protect(path: "visits:save_visit", arguments: &args, encryption: history.earlier)
            visit = [
                "id": object, "place": NSNull(), "sealed_place": try #require(args["p_place"]),
                "place_revision": history.revision.encryptionID, "start_date": "2027-06-03",
            ]
            raw = [
                "id": object, "start_date": "2027-06-03",
                "place": ["name": "private-raw", "latitude": 31.123452, "longitude": 32.178043],
            ]
            legacyVisit = try MemoryLegacyReadTests.withheld(
                raw, null: ["place"], absent: ["sealed_place", "place_revision"]
            )
            let itemID = UUID().encryptionID
            title = try history.current.sealText("Swim", for: ContentBinding(
                "together_item", object: itemID, revision: itemID
            ))
            item = ["id": itemID, "title": title, "added_by_user_id": history.pair.bob.id.encryptionID]
            rawItem = ["id": object, "title": "private-list", "added_by_user_id": history.pair.alice.id.encryptionID]
            legacyItem = try MemoryLegacyReadTests.withheld(rawItem, null: ["title"])
        }

        func read(visits: [Row], items: [Row], couple: String? = nil) throws -> Row {
            try history.reveal("visits:get_visits", [
                "couple_id": couple ?? history.pair.couple.encryptionID, "visits": visits, "items": items,
            ], as: Row.self)
        }
    }

    @Test func withheldVisitsAndListItemsReadLikeMissingKeysBesideTheirSignedSiblings() throws {
        let rows = try VisitRows()
        let result = try rows.read(visits: [rows.legacyVisit, rows.visit], items: [rows.item, rows.legacyItem])
        let visits = try #require(result["visits"] as? [Row])
        #expect(try Self.json(visits[0]) == Self.json(visits[1]))
        #expect(visits[0]["start_date"] as? String == "2027-06-03")
        let items = try #require(result["items"] as? [Row])
        #expect(items[0]["title"] as? String == "Swim")
        #expect(items[1]["unreadable"] as? Bool == true && (items[1]["title"] as? String)?.isEmpty == true)
        #expect(try !Self.json(result).contains("private-"))
        #expect(throws: ContentProtectionError.wrongContext) {
            try rows.read(visits: [rows.legacyVisit], items: [], couple: UUID().encryptionID)
        }
    }

    @Test func aVisitOrListItemWithARawPlaceTitleOrPartialMarkerIsRefused() throws {
        let rows = try VisitRows()
        let visits: [Row] = [
            rows.raw, rows.legacyVisit.merging(["place": try #require(rows.raw["place"])]) { $1 },
            rows.legacyVisit.merging(["sealed_place": try #require(rows.visit["sealed_place"])]) { $1 },
            rows.legacyVisit.merging(["place_revision": rows.history.revision.encryptionID]) { $1 },
            rows.legacyVisit.merging(["legacy_withheld": false]) { $1 },
        ]
        for visit in visits {
            #expect(throws: ContentProtectionError.wrongContext) { try rows.read(visits: [visit], items: [rows.item]) }
        }
        let items: [Row] = [
            rows.rawItem, rows.legacyItem.merging(["title": "private-list"]) { $1 },
            rows.legacyItem.merging(["title": rows.title]) { $1 },
            rows.legacyItem.merging(["unreadable": true]) { $1 },
            rows.legacyItem.merging(["legacy_withheld": "true"]) { $1 },
        ]
        for item in items {
            #expect(throws: (any Error).self) { try rows.read(visits: [rows.visit], items: [rows.item, item]) }
        }
    }

    @Test func aWriteMayAnswerWithAWithheldRowButNotAMissingKeyOrAPartialMarker() throws {
        let history = History()
        let id = history.object.encryptionID
        let title = try Self.withheld(["id": id, "title": "private", "target_date": "2027-01-01"], null: ["title"])
        let place = try Self.withheld(
            ["id": id, "place": ["name": "private", "latitude": 1, "longitude": 2]], null: ["place"]
        )
        let plan = try Self.withheld(["plan_id": id, "title": "private", "saved_by_me": true], null: ["title"])
        let answers: [(String, Row)] = [
            ("countdowns:save_countdown", title), ("visits:save_visit", place),
            ("visits:save_together_item", title), ("visits:set_together_item_done", title),
            ("callPlans:save_call_plan", plan), ("callPlans:skip_call_plan", plan),
        ]
        for (path, row) in answers {
            let read = try history.reveal(path, row, as: Row.self)
            #expect(read["unreadable"] as? Bool == true && read["legacy_withheld"] == nil, "\(path)")
            #expect(throws: ContentProtectionError.wrongContext) {
                try history.reveal(path, Self.marked(row, "1"), as: Row.self)
            }
            let leak: Row = path == "visits:save_visit"
                ? ["place": ["name": "private", "latitude": 1, "longitude": 2]] : ["title": "private"]
            #expect(throws: ContentProtectionError.wrongContext) {
                try history.reveal(path, row.merging(leak) { $1 }, as: Row.self)
            }
        }
        let sealed: Row = [
            "id": id, "title_revision": history.revision.encryptionID, "title": try history.seal("countdown_title"),
        ]
        #expect(throws: ContentProtectionError.missingKey) {
            try history.reveal("countdowns:save_countdown", sealed, as: Row.self)
        }
    }
}

// MARK: - A tick after a key rotation

extension MemoryLegacyReadTests {
    /// The add and every tick seal the title for the item id. Each operation owns its own retry
    /// bytes, so an earlier operation's ciphertext neither blocks nor stands in for a later one.
    @Test func aFreshTickAfterRotationSealsAgainWhileEarlierOperationsKeepTheirReceiptCheck() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().encryptionID)
        let service = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
        defer { try? service.purge() }
        let pair = EncryptionFixture.Pair()
        let old = pair.session(for: pair.alice)
        let next = Self.rotated(pair, previous: old)
        let item = UUID().encryptionID
        func operation(_ path: String) -> (String, Row) {
            var args: Row = ["p_item_id": item, "p_client_operation_id": UUID().encryptionID, "p_title": " Swim "]
            if path.hasSuffix("done") { args["p_done"] = true }
            return (path, args)
        }
        func seal(_ operation: (String, Row)) throws -> String {
            var args = operation.1
            try MemoryProtection.protect(path: operation.0, arguments: &args, encryption: service)
            return try #require(args["p_title"] as? String)
        }
        let binding = ContentBinding("together_item", object: item, revision: item)
        service.install(old)
        let add = operation("visits:save_together_item")
        let queuedTick = operation("visits:set_together_item_done")
        let added = try seal(add)
        let queued = try seal(queuedTick)
        #expect(try seal(add) == added && seal(queuedTick) == queued)

        service.install(next)
        let tick = operation("visits:set_together_item_done")
        let ticked = try seal(tick)
        #expect(try service.inspect(ticked).epoch == next.identity.epochID)
        #expect(try service.inspect(ticked).binding == binding)
        #expect(try service.openText(ticked, for: binding, author: pair.alice.id) == "Swim")
        #expect(try seal(tick) == ticked)

        Self.expectReceiptCheck(for: [add, queuedTick], after: next, from: pair.epoch, seal: seal)
        let reissued = try PaeoniaEncryption.$pendingIdentity.withValue(next.identity) {
            try PaeoniaEncryption.$retryEpoch.withValue(pair.epoch) { try seal(add) }
        }
        #expect(reissued != added && reissued != ticked)
        #expect(try service.inspect(reissued).epoch == next.identity.epochID)
        #expect(try seal(tick) == ticked)
    }

    /// Each earlier operation still needs its receipt checked, and only for its own key period.
    static func expectReceiptCheck(
        for operations: [(String, Row)], after next: EncryptionSession, from epoch: UUID,
        seal: ((String, Row)) throws -> String
    ) {
        for earlier in operations {
            #expect(throws: ContentProtectionError.revoked) { try seal(earlier) }
            PaeoniaEncryption.$pendingIdentity.withValue(next.identity) {
                #expect(throws: RotationRequired(previousEpoch: epoch)) { try seal(earlier) }
                PaeoniaEncryption.$retryEpoch.withValue(UUID()) {
                    #expect(throws: ContentProtectionError.revoked) { try seal(earlier) }
                }
            }
        }
    }

    static func rotated(_ pair: EncryptionFixture.Pair, previous: EncryptionSession) -> EncryptionSession {
        let device = UUID(), epoch = UUID(), archive = UUID()
        let signing = P256.Signing.PrivateKey()
        let secret = SymmetricKey(size: .bits256)
        var archives = previous.archives
        archives[archive] = secret
        var epochs = previous.epochs
        epochs[epoch] = SymmetricKey(size: .bits256)
        var signers = previous.signers
        signers[device] = VerifiedSigner(author: pair.alice.id, archive: archive, key: signing.publicKey)
        return EncryptionSession(
            identity: EncryptionIdentity(
                userID: pair.alice.id, deviceID: device, coupleID: pair.couple, partnerID: pair.bob.id, epochID: epoch
            ),
            archiveID: archive, archiveKey: secret, signingKey: signing,
            archives: archives, epochs: epochs, signers: signers
        )
    }
}
