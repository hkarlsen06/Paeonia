import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

struct WidgetMediaRecoveryTests {
    @Test func aWithheldDrawingCarriesOnlyTheUnavailableCursor() throws {
        let history = History()
        let revision = UUID().encryptionID
        let row: Row = [
            "revision_id": revision, "couple_id": history.pair.couple.encryptionID,
            "created_at": "2026-10-01", "payload_media_asset_id": NSNull(), "legacy_withheld": true
        ]
        let drawing = try #require(history.revisions([row]).first)
        #expect(drawing["revision_id"] as? String == revision)
        #expect(drawing["legacy_withheld"] == nil && drawing["unreadable"] as? Bool == true)
        for (field, value): (String, Any) in [
            ("bounds", "private"), ("active_revision_author_name", "name"), ("payload_media_asset_id", revision),
            ("legacy_withheld", 1), ("legacy_withheld", false), ("legacy_withheld", "true")
        ] {
            var invalid = row
            invalid[field] = value
            #expect(throws: ContentProtectionError.wrongContext) { try history.revisions([invalid]) }
        }
    }

    @Test func preservesTheCanvasPointerAndHistoryCursorWithoutDrawingOrPreviewData() throws {
        let history = History()
        let old = try Drawing(history.partner)
        let fresh = try Drawing(history.current)
        let rows = try history.revisions([fresh.revisionRow, old.revisionRow])
        try #require(rows.count == 2)
        #expect((rows[0]["bounds"] as? Row)?["canvasSide"] as? Double == 420)
        #expect(rows[1]["created_at"] as? String == "2026-10-01")
        #expect(rows[1]["revision_id"] as? String == old.revision.encryptionID)
        #expect(rows[1]["unreadable"] as? Bool == true)
        #expect(rows[1]["payload_media_asset_id"] is NSNull)
        #expect(rows[1]["bounds"] == nil && rows[1]["payload_storage_path"] == nil)
        let canvas: Row = [
            "couple_id": history.pair.couple.encryptionID, "active_revision_id": old.revision.encryptionID,
            "active_revision_author_user_id": old.author.encryptionID, "active_revision_author_name": "Old name",
            "payload_media_asset_id": old.asset.encryptionID, "bounds": old.sealed, "revision_description_version": 37
        ]
        let output = try history.reveal("widget:get_widget_canvas", [canvas], as: [Row].self)
        let hidden = try #require(output.first)
        #expect(hidden["active_revision_id"] as? String == old.revision.encryptionID)
        #expect(hidden["unreadable"] as? Bool == true && hidden["payload_media_asset_id"] is NSNull)
        #expect(hidden["active_revision_author_name"] == nil && hidden["bounds"] == nil)
        #expect(hidden["revision_description_version"] == nil)
        var foreign = canvas
        foreign["couple_id"] = UUID().encryptionID
        #expect(throws: ContentProtectionError.wrongContext) {
            try history.reveal("widget:get_widget_canvas", [foreign], as: [Row].self)
        }
    }

    @Test func partialHistoryDoesNotTurnAnUnavailableDescriptionIntoADeletion() throws {
        let history = History()
        let old = try Drawing(history.partner)
        let original = history.pair.session(for: history.pair.bob)
        var partial = history.session()
        partial.released[history.pair.epoch] = try original.sharedKey(for: history.pair.epoch)
        history.current.install(partial)
        let hidden = try history.revisions([old.revisionRow])[0]
        #expect(hidden["bounds"] == nil && hidden["unreadable"] as? Bool == true)
        let description = try #require(old.bounds.accessibilityText)
        let header = try history.partner.inspect(description)
        partial.releasedItems[header.encoded.transcriptHash] = try original.wrappingKey(for: header)
        history.current.install(partial)
        let restored = try history.revisions([old.revisionRow])[0]
        #expect(restored["unreadable"] == nil)
        #expect((restored["bounds"] as? Row)?["accessibilityText"] as? String == "A green leaf")
    }

    @Test func oldGeometryStillRequiresTheDescriptionAndEveryLaterRowToVerify() throws {
        let history = History()
        let old = try Drawing(history.partner)
        let fresh = try Drawing(history.current)
        var bad = old.revisionRow
        let wrongAuthor = try MediaDescriptionProtection.seal(
            "Wrong author", object: old.revision, revision: UUID(), encryption: history.current
        )
        bad["bounds"] = ["sealed": old.bounds.sealed, "accessibilityText": wrongAuthor]
        #expect(throws: ContentProtectionError.wrongContext) { try history.revisions([bad]) }
        bad["bounds"] = ["sealed": old.bounds.sealed, "accessibilityText": "plaintext"]
        #expect(throws: ContentProtectionError.malformed) { try history.revisions([bad]) }
        bad = old.revisionRow
        bad["revision_id"] = fresh.revision.encryptionID
        #expect(throws: ContentProtectionError.wrongContext) { try history.revisions([bad]) }
        bad = fresh.revisionRow
        bad["payload_media_asset_id"] = old.asset.encryptionID
        #expect(throws: ContentProtectionError.wrongContext) { try history.revisions([old.revisionRow, bad]) }
        let signed = try #require(old.bounds.accessibilityText)
        let ending = try #require(signed.lastIndex(of: "."))
        let signature = try #require(old.bounds.sealed.split(separator: ".").last)
        let mismatched = String(signed[...ending]) + signature
        bad = old.revisionRow
        bad["bounds"] = ["sealed": old.bounds.sealed, "accessibilityText": mismatched]
        #expect(throws: ContentProtectionError.invalidSignature) { try history.revisions([bad]) }
        history.current.install(history.session(trustPartner: false))
        #expect(throws: ContentProtectionError.unverified) { try history.revisions([old.revisionRow]) }
    }

    @Test func historyUsesItsOwnFieldsAndDoesNotTrustLocalAvailabilityFlagsFromTheServer() throws {
        let history = History()
        let old = try Drawing(history.partner)
        var row = old.revisionRow
        row["active_revision_id"] = old.revision.encryptionID
        row["active_revision_author_user_id"] = old.author.encryptionID
        row["author_user_id"] = history.pair.bob.id.encryptionID
        #expect(throws: ContentProtectionError.wrongContext) { try history.revisions([row]) }
        row = old.revisionRow
        row["unreadable"] = true
        #expect(throws: ContentProtectionError.wrongContext) { try history.revisions([row]) }
        row = old.revisionRow
        row["bounds"] = old.sealed.merging(["canvasSide": 420]) { _, new in new }
        #expect(throws: ContentProtectionError.malformed) { try history.revisions([row]) }
        row = old.revisionRow
        row["payload_media_asset_id"] = NSNull()
        let hidden = try history.revisions([row])[0]
        #expect(hidden["bounds"] == nil && hidden["unreadable"] == nil)
    }

    @Test func oldPersonalDraftKeepsItsQuestionAndCannotBeReplacedWithSharedBounds() throws {
        let history = History()
        let prior = try Drawing(history.previous, personal: true)
        let current = try Drawing(history.current, personal: true)
        let wrongScope = try Drawing(history.previous)
        let draft: Row = ["drawing": prior.row, "question": ["answer_text": "Today"]]
        for path in ["firstDay:start_first_day_draft", "firstDay:get_first_day_draft"] {
            let result = try history.reveal(path, draft, as: Row.self)
            #expect((result["question"] as? Row)?["answer_text"] as? String == "Today")
            #expect(result["drawing"] is NSNull && result["drawing_unreadable"] as? Bool == true)
            let fresh = try history.reveal(path, ["drawing": current.row], as: Row.self)
            #expect((fresh["drawing"] as? Row)?["media_asset_id"] as? String == current.asset.encryptionID)
            #expect(throws: ContentProtectionError.wrongContext) {
                try history.reveal(path, ["drawing": wrongScope.row], as: Row.self)
            }
            #expect(throws: ContentProtectionError.malformed) {
                try history.reveal(path, ["drawing": "not a drawing"], as: Row.self)
            }
        }
        let pending = try history.revisions([current.revisionRow])[0]
        #expect((pending["bounds"] as? Row)?["canvasSide"] as? Double == 420)
        let notGranted = try Drawing(history.partner, personal: true)
        #expect(throws: ContentProtectionError.wrongContext) { try history.revisions([notGranted.revisionRow]) }
    }

    @Test func favoritesKeepTheirPlaceAndLookBackKeepsItsSchedule() throws {
        let history = History()
        let old = try Drawing(history.partner)
        let fresh = try Drawing(history.current)
        let favoritesPath = "favorites:get_favorite_summaries"
        let saved = try history.reveal(favoritesPath, [old.favorite, fresh.favorite], as: [Row].self)
        try #require(saved.count == 2)
        #expect(saved[0]["target_id"] as? String == old.revision.encryptionID)
        let summary = try #require(saved[0]["summary"] as? Row)
        #expect(summary["unreadable"] as? Bool == true)
        #expect(summary["occurred_at"] as? String == "2026-10-01")
        #expect(summary["media_asset_id"] is NSNull && summary["bounds"] == nil)
        #expect((saved[1]["summary"] as? Row)?["media_asset_id"] as? String == fresh.asset.encryptionID)
        let lookBackPath = "lookBack:get_look_back"
        let page = try history.reveal(lookBackPath, old.lookBack, as: Row.self)
        #expect(page["item"] is NSNull && page["ends_at"] as? String == "tomorrow")
        let next = try history.reveal(lookBackPath, fresh.lookBack, as: Row.self)
        let item = try #require(next["item"] as? Row)
        let drawing = try #require(item["drawing"] as? Row)
        #expect(drawing["canvas_side"] as? Double == 420 && drawing["bounds"] == nil)
        let draft = try Drawing(history.previous, personal: true)
        #expect(throws: ContentProtectionError.wrongContext) {
            try history.reveal(favoritesPath, [draft.favorite], as: [Row].self)
        }
        #expect(throws: ContentProtectionError.wrongContext) {
            try history.reveal(lookBackPath, draft.lookBack, as: Row.self)
        }
    }

    @Test func aMissingPhotoClearsOnlyItsOwnSideAndStillVerifiesTheOtherSide() throws {
        let history = History()
        let old = try photo(history.partner)
        let current = try photo(history.current)
        let result = try history.photos(own: current, other: old)
        #expect(result["from_partner"] is NSNull)
        let mine = try #require(result["from_me"] as? Row)
        #expect(mine["width"] as? Int == 20 && mine["height"] as? Int == 10)
        #expect(mine["encrypted_media"] == nil)
        let prior = try photo(history.previous)
        let empty = try history.photos(own: prior, other: old)
        #expect(empty["from_me"] is NSNull && empty["from_partner"] is NSNull)
        #expect(throws: ContentProtectionError.malformed) { try history.photos(own: prior, other: "bad row") }
        #expect(throws: ContentProtectionError.wrongContext) { try history.photos(own: prior, other: current) }
        var mismatched = old
        mismatched["media_asset_id"] = UUID().encryptionID
        #expect(throws: ContentProtectionError.wrongContext) { try history.photos(own: prior, other: mismatched) }
        history.current.install(history.session(trustPartner: false))
        #expect(throws: ContentProtectionError.unverified) { try history.photos(own: prior, other: old) }
        history.current.install(history.pair.session(for: history.pair.bob))
        let restored = try history.photos(own: prior, other: old)
        #expect((restored["from_partner"] as? Row)?["width"] as? Int == 20)
        #expect((restored["from_me"] as? Row)?["height"] as? Int == 10)
    }
}

private extension WidgetMediaRecoveryTests {
    typealias Row = [String: Any]

    struct History {
        let pair = EncryptionFixture.Pair()
        let partner = PaeoniaEncryption.inMemory()
        let previous = PaeoniaEncryption.inMemory()
        let current = PaeoniaEncryption.inMemory()
        let phone = EncryptionFixture.Member()

        init() {
            partner.install(pair.session(for: pair.alice))
            previous.install(pair.session(for: pair.bob))
            current.install(session())
        }

        // The replacement phone still verifies both previous signers without either previous key.
        func session(trustPartner: Bool = true) -> EncryptionSession {
            let epoch = UUID()
            var signers = pair.session(for: pair.bob).signers
            if !trustPartner { signers[pair.alice.device] = nil }
            signers[phone.device] = VerifiedSigner(
                author: pair.bob.id, archive: phone.archive, key: phone.signing.publicKey
            )
            return EncryptionSession(
                identity: EncryptionIdentity(
                    userID: pair.bob.id, deviceID: phone.device, coupleID: pair.couple,
                    partnerID: pair.alice.id, epochID: epoch
                ),
                archiveID: phone.archive, archiveKey: phone.key, signingKey: phone.signing,
                archives: [phone.archive: phone.key], epochs: [epoch: SymmetricKey(size: .bits256)], signers: signers
            )
        }

        func reveal<T>(_ path: String, _ value: Any, as: T.Type) throws -> T {
            var result = value
            try WidgetMediaProtection.reveal(path: path, value: &result, encryption: current)
            return try #require(result as? T)
        }

        func revisions(_ rows: [Row]) throws -> [Row] {
            try reveal("widget:get_widget_drawing_revisions", rows, as: [Row].self)
        }

        func photos(own: Any, other: Any) throws -> Row {
            try reveal("widgetPhotos:get_widget_photos", ["from_me": own, "from_partner": other], as: Row.self)
        }
    }

    struct Drawing {
        let revision = UUID()
        let asset = UUID()
        let author: UUID
        let bounds: SealedWidgetBounds

        init(_ service: PaeoniaEncryption, personal: Bool = false) throws {
            author = try service.requireIdentity().userID
            bounds = try SealedWidgetBounds.seal(
                .init(x: 1, y: 2, width: 25, height: 35, canvasSide: 420, strokeCount: 1, pointCount: 3),
                description: "A green leaf",
                scope: .init(mediaID: asset, revisionID: revision, author: author, personal: personal),
                operation: UUID(), encryption: service
            )
        }

        var sealed: Row { ["sealed": bounds.sealed, "accessibilityText": bounds.accessibilityText ?? NSNull()] }

        var row: Row {
            ["media_asset_id": asset.encryptionID, "revision_id": revision.encryptionID, "bounds": sealed]
        }

        var revisionRow: Row {
            [
                "payload_media_asset_id": asset.encryptionID, "author_user_id": author.encryptionID,
                "revision_id": revision.encryptionID, "created_at": "2026-10-01", "bounds": sealed,
                "payload_storage_path": "private-path", "revision_description_version": 37
            ]
        }

        var favorite: Row {
            let summary: Row = [
                "author_user_id": author.encryptionID, "occurred_at": "2026-10-01",
                "media_asset_id": asset.encryptionID, "bounds": sealed
            ]
            return ["kind": "widget_drawing", "target_id": revision.encryptionID, "summary": summary]
        }

        var lookBack: Row {
            var drawing = row
            drawing["author_user_id"] = author.encryptionID
            return ["ends_at": "tomorrow", "item": ["kind": "drawing", "drawing": drawing] as Row]
        }
    }

    func photo(_ service: PaeoniaEncryption) throws -> Row {
        let item = MediaFileIdentity(
            id: UUID(), ownerUserID: try service.requireIdentity().userID, parentID: UUID(),
            reserveOperationID: UUID(), purpose: "widget_photo", mediaType: "image"
        )
        let upload = try EncryptedMedia.seal(
            EncryptedMediaTests.photo(), metadata: EncryptedMediaTests.jpeg,
            item: item, audience: .shared, encryption: service
        )
        let descriptor = try JSONSerialization.jsonObject(with: JSONEncoder().encode(upload.reference))
        return [
            "id": UUID().encryptionID, "media_asset_id": item.id.encryptionID,
            "sender_user_id": item.ownerUserID.encryptionID, "encrypted_media": descriptor
        ]
    }
}
