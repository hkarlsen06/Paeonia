import Foundation

/// The geometry and drawing statistics are immutable. A signed alternative can change
/// independently, including after a first-day drawing has been shared.
nonisolated struct WidgetDrawingGeometry: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let canvasSide: Double
    let strokeCount: Int
    let pointCount: Int

    func validate() throws {
        guard [x, y, width, height].allSatisfy({ $0.isFinite && abs($0) <= 65_536 }),
              width >= 0, height >= 0, WidgetCanvasSide.range.contains(canvasSide),
              (0...5_000).contains(strokeCount), (0...200_000).contains(pointCount) else {
            throw ContentProtectionError.malformed
        }
    }
}

nonisolated struct SealedWidgetBounds: Codable, Equatable, Sendable {
    let sealed: String
    let accessibilityText: String?

    struct Scope: Sendable {
        let mediaID: UUID
        let revisionID: UUID
        let author: UUID
        let personal: Bool

        var binding: ContentBinding {
            ContentBinding(
                personal ? "widget_draft_bounds" : "widget_bounds",
                object: mediaID.encryptionID, revision: mediaID.encryptionID, audience: personal ? .personal : .shared
            )
        }
    }

    static func seal(
        _ geometry: WidgetDrawingGeometry, description: String?, scope: Scope, operation: UUID,
        encryption: PaeoniaEncryption
    ) throws -> Self {
        guard try encryption.requireIdentity().userID == scope.author else { throw ContentProtectionError.wrongContext }
        try geometry.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let sealed = try encryption.seal(encoder.encode(geometry), for: scope.binding)
        let text = try description.map { value in
            guard value.unicodeScalars.count <= 500 else { throw ContentProtectionError.malformed }
            return try MediaDescriptionProtection.seal(
                value, object: scope.revisionID, revision: operation, encryption: encryption, personal: scope.personal
            )
        }
        return Self(sealed: sealed, accessibilityText: text)
    }

    /// Only a fresh transfer listing can authorize sharing the owner's verified personal drawing.
    func grant(_ item: MediaFileIdentity, encryption: PaeoniaEncryption) throws -> Self {
        guard try encryption.requireIdentity().userID == item.ownerUserID else {
            throw ContentProtectionError.wrongContext
        }
        let source = Scope(mediaID: item.id, revisionID: item.parentID, author: item.ownerUserID, personal: true)
        let shared = Scope(mediaID: item.id, revisionID: item.parentID, author: item.ownerUserID, personal: false)
        let (geometry, description) = try open(scope: source, encryption: encryption)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let sealed = try encryption.sealGrant(encoder.encode(geometry), for: shared.binding)
        let text = try description.map {
            try MediaDescriptionProtection.grant($0, object: item.parentID, revision: item.id, encryption: encryption)
        }
        return Self(sealed: sealed, accessibilityText: text)
    }

    func open(
        scope: Scope, encryption: PaeoniaEncryption
    ) throws -> (geometry: WidgetDrawingGeometry, description: String?) {
        let geometry: WidgetDrawingGeometry?
        do {
            geometry = try openGeometry(scope: scope, encryption: encryption)
        } catch ContentProtectionError.missingKey {
            // An independently signed edit still needs its own author, scope and signature checks.
            geometry = nil
        }
        let text = try accessibilityText.map { value in
            let text = try MediaDescriptionProtection.open(
                value, object: scope.revisionID, author: scope.author, encryption: encryption, personal: scope.personal
            )
            guard text.unicodeScalars.count <= 500 else { throw ContentProtectionError.malformed }
            return text
        }
        guard let geometry else { throw ContentProtectionError.missingKey }
        return (geometry, text)
    }

    private func openGeometry(scope: Scope, encryption: PaeoniaEncryption) throws -> WidgetDrawingGeometry {
        guard sealed.utf8.count <= 2_048 else { throw ContentProtectionError.malformed }
        let clear = try encryption.open(sealed, for: scope.binding, author: scope.author)
        guard clear.count <= 512 else { throw ContentProtectionError.malformed }
        let geometry = try JSONDecoder().decode(WidgetDrawingGeometry.self, from: clear)
        try geometry.validate()
        return geometry
    }
}

nonisolated enum WidgetMediaProtection {
    private typealias Row = [String: Any]

    static func handles(_ path: String) -> Bool {
        [
            "widget:get_widget_canvas", "widget:get_widget_drawing_revisions", "widgetPhotos:get_widget_photos",
            "firstDay:start_first_day_draft", "firstDay:get_first_day_draft",
            "favorites:get_favorite_summaries", "lookBack:get_look_back", "recap:get_recap_moments"
        ].contains(path)
    }

    static func reveal(path: String, value: inout Any, encryption: PaeoniaEncryption) throws {
        switch path {
        case "widget:get_widget_canvas", "widget:get_widget_drawing_revisions":
            guard let rows = value as? [Row] else { throw ContentProtectionError.malformed }
            let active = path == "widget:get_widget_canvas"
            value = try rows.map { try canvas($0, active: active, encryption: encryption) }
        case "widgetPhotos:get_widget_photos":
            value = try photos(value, encryption: encryption)
        case "firstDay:start_first_day_draft", "firstDay:get_first_day_draft":
            value = try draft(value, encryption: encryption)
        case "favorites:get_favorite_summaries":
            value = try favorites(value, encryption: encryption)
        case "lookBack:get_look_back":
            value = try lookBack(value, encryption: encryption)
        case "recap:get_recap_moments":
            value = try recapMoments(value, encryption: encryption)
        default:
            throw ContentProtectionError.wrongContext
        }
    }

    private static func canvas(_ row: Row, active: Bool, encryption: PaeoniaEncryption) throws -> Row {
        guard row["unreadable"] == nil else { throw ContentProtectionError.wrongContext }
        if let couple = row["couple_id"], try id(couple) != encryption.requireIdentity().coupleID {
            throw ContentProtectionError.wrongContext
        }
        guard let asset = row["payload_media_asset_id"], !(asset is NSNull) else {
            // A hidden or missing drawing carries no geometry or accessible description.
            return row.filter { $0.key != "bounds" }
        }
        let bounds = try openBounds(
            row, source: .canvas, revision: id(row[active ? "active_revision_id" : "revision_id"]),
            author: id(row[active ? "active_revision_author_user_id" : "author_user_id"]), encryption: encryption
        )
        guard let bounds else { return unavailableRevision(row) }
        var output = row
        output["bounds"] = bounds
        return output
    }

    /// Preserve both history cursor columns and the current canvas pointer, without a visible payload.
    private static func unavailableRevision(_ row: Row) -> Row {
        var output = row.filter { key, _ in
            [
                "canvas_id", "couple_id", "active_revision_id", "active_revision_moderation_status",
                "active_revision_deleted_at", "canvas_created_at", "canvas_updated_at", "sync_updated_at",
                "revision_id", "author_user_id", "parent_revision_id", "moderation_status", "deleted_at",
                "created_at", "updated_at"
            ].contains(key)
        }
        output["payload_media_asset_id"] = NSNull()
        output["unreadable"] = true
        return output
    }

    private enum Source { case canvas, draft, shared }

    private static func openBounds(
        _ row: Row, source: Source, revision: UUID, author: UUID, encryption: PaeoniaEncryption
    ) throws -> Row? {
        let asset = try id(row[source == .canvas ? "payload_media_asset_id" : "media_asset_id"])
        guard let bounds = row["bounds"] as? Row,
              bounds.keys.allSatisfy({ $0 == "sealed" || $0 == "accessibilityText" }) else {
            throw ContentProtectionError.malformed
        }
        let payload = try JSONDecoder().decode(
            SealedWidgetBounds.self, from: JSONSerialization.data(withJSONObject: bounds)
        )
        let identity = try encryption.requireIdentity()
        let personal = try encryption.inspect(payload.sealed).binding.audience == .personal
        // The owner can see a first-day drawing on the canvas while its shared grant is pending.
        if personal {
            guard source != .shared, author == identity.userID else { throw ContentProtectionError.wrongContext }
        } else {
            guard source != .draft, author == identity.userID || author == identity.partnerID else {
                throw ContentProtectionError.wrongContext
            }
        }
        let scope = SealedWidgetBounds.Scope(mediaID: asset, revisionID: revision, author: author, personal: personal)
        let opened: (geometry: WidgetDrawingGeometry, description: String?)
        do {
            opened = try payload.open(scope: scope, encryption: encryption)
        } catch ContentProtectionError.missingKey {
            return nil
        }
        let geometry = opened.geometry
        var values: Row = [
            "x": geometry.x, "y": geometry.y, "width": geometry.width,
            "height": geometry.height, "canvasSide": geometry.canvasSide
        ]
        values["accessibilityText"] = opened.description
        return values
    }

    private static func draft(_ value: Any, encryption: PaeoniaEncryption) throws -> Row {
        guard var draft = value as? Row else { throw ContentProtectionError.malformed }
        guard draft["drawing_unreadable"] == nil else { throw ContentProtectionError.wrongContext }
        guard var drawing = try optionalRow(draft["drawing"]) else { return draft }
        if let bounds = try openBounds(
            drawing, source: .draft, revision: id(drawing["revision_id"]),
            author: encryption.requireIdentity().userID, encryption: encryption
        ) {
            drawing["bounds"] = bounds
            draft["drawing"] = drawing
        } else {
            draft["drawing"] = NSNull()
            draft["drawing_unreadable"] = true
        }
        return draft
    }

    private static func photos(_ value: Any, encryption: PaeoniaEncryption) throws -> Row {
        guard var state = value as? Row else { throw ContentProtectionError.malformed }
        for key in ["from_me", "from_partner"] {
            guard let photo = try optionalRow(state[key]) else { continue }
            state[key] = try widgetPhoto(photo, own: key == "from_me", encryption: encryption)
        }
        return state
    }

    private static func widgetPhoto(_ row: Row, own: Bool, encryption: PaeoniaEncryption) throws -> Any {
        guard let values = row["encrypted_media"] as? Row else { throw ContentProtectionError.malformed }
        let reference = try JSONDecoder().decode(
            EncryptedMediaReference.self, from: JSONSerialization.data(withJSONObject: values)
        )
        let requester = try encryption.requireIdentity()
        guard try id(row["media_asset_id"]) == reference.item.id,
              try id(row["sender_user_id"]) == reference.item.ownerUserID,
              reference.item.ownerUserID == (own ? requester.userID : requester.partnerID),
              MediaReadContext(.widgetPhoto).accepts(reference.item) else { throw ContentProtectionError.wrongContext }
        let metadata: EncryptedMediaMetadata
        do {
            metadata = try EncryptedMedia.metadata(reference: reference, encryption: encryption)
        } catch ContentProtectionError.missingKey {
            return NSNull()
        }
        var result = row
        result["encrypted_media"] = nil
        result["width"] = metadata.width
        result["height"] = metadata.height
        return result
    }

    private static func favorites(_ value: Any, encryption: PaeoniaEncryption) throws -> [Row] {
        guard let rows = value as? [Row] else { throw ContentProtectionError.malformed }
        return try rows.map { row in
            guard row["kind"] as? String == "widget_drawing" else { return row }
            guard var summary = row["summary"] as? Row else { throw ContentProtectionError.malformed }
            guard summary["unreadable"] == nil else { throw ContentProtectionError.wrongContext }
            if let bounds = try openBounds(
                summary, source: .shared, revision: id(row["target_id"]),
                author: id(summary["author_user_id"]), encryption: encryption
            ) {
                summary["bounds"] = bounds
            } else {
                summary = summary.filter { ["author_user_id", "occurred_at"].contains($0.key) }
                summary["media_asset_id"] = NSNull()
                summary["unreadable"] = true
            }
            var result = row
            result["summary"] = summary
            return result
        }
    }

    private static func lookBack(_ value: Any, encryption: PaeoniaEncryption) throws -> Row {
        guard var response = value as? Row else { throw ContentProtectionError.malformed }
        guard let item = try optionalRow(response["item"]) else { return response }
        response["item"] = try lookBackItem(item, encryption: encryption) ?? NSNull()
        return response
    }

    private static func recapMoments(_ value: Any, encryption: PaeoniaEncryption) throws -> [Row] {
        guard let items = value as? [Row] else { throw ContentProtectionError.malformed }
        return try items.compactMap { try lookBackItem($0, encryption: encryption) }
    }

    /// Nil when this phone lacks the key of the item's drawing.
    private static func lookBackItem(_ value: Row, encryption: PaeoniaEncryption) throws -> Row? {
        var item = value
        guard var row = try optionalRow(item["drawing"]) else {
            guard item["kind"] as? String != "drawing" else { throw ContentProtectionError.malformed }
            return item
        }
        guard item["kind"] as? String == "drawing",
              try optionalRow(item["memory"]) == nil, try optionalRow(item["question"]) == nil else {
            throw ContentProtectionError.wrongContext
        }
        guard let bounds = try openBounds(
            row, source: .shared, revision: id(row["revision_id"]),
            author: id(row["author_user_id"]), encryption: encryption
        ) else { return nil }
        row["canvas_side"] = bounds["canvasSide"]
        row["bounds"] = nil
        item["drawing"] = row
        return item
    }

    private static func optionalRow(_ value: Any?) throws -> Row? {
        guard let value, !(value is NSNull) else { return nil }
        guard let row = value as? Row else { throw ContentProtectionError.malformed }
        return row
    }

    private static func id(_ value: Any?) throws -> UUID {
        guard let text = value as? String, let id = UUID(uuidString: text) else {
            throw ContentProtectionError.malformed
        }
        return id
    }
}
