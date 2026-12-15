import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

nonisolated struct DataExportMediaTests {
    struct Drawing {
        let bytes: Data
        let upload: EncryptedMedia.Upload
        let path: String
        var row: DataExportFixture.Row

        init(_ fixture: DataExportFixture, byte: UInt8 = 0x51) throws {
            bytes = Data(repeating: byte, count: 1_050_000) + Data("drawing-tail".utf8)
            let item = MediaFileIdentity(
                id: UUID(), ownerUserID: fixture.pair.alice.id, parentID: UUID(),
                reserveOperationID: UUID(), purpose: "widget_drawing_payload", mediaType: "drawing_payload"
            )
            upload = try EncryptedMedia.seal(
                bytes, metadata: .init(mimeType: "application/octet-stream", fileExtension: "pkdrawing"),
                item: item, audience: .shared, encryption: fixture.encryption
            )
            path = "files/shared-drawings/2026-12-10_\(item.id.encryptionID).bin"
            let data = try JSONEncoder().encode(upload.reference)
            row = try #require(JSONSerialization.jsonObject(with: data) as? DataExportFixture.Row)
            row["file"] = path
            row["upload_status"] = "finalized"
            row["storage_delete_status"] = "none"
            row["couple_id"] = fixture.pair.couple.encryptionID
        }

        func part(_ fixture: DataExportFixture, bytes: Data? = nil) throws -> Data {
            try fixture.part([row], table: "media_assets", media: (path, bytes ?? upload.data))
        }
    }

    @Test func streamingMediaUsesOriginalExtensionAndNeverExportsFileKeys() async throws {
        let fixture = DataExportFixture()
        let drawing = try Drawing(fixture)
        let part = try drawing.part(fixture)
        #expect(!part.contains(Data("drawing-tail".utf8)))
        let receipt = try await fixture.download(part, files: 1)
        let zip = try Data(contentsOf: #require(receipt.files.first))
        let range = try #require(zip.range(of: drawing.bytes))
        #expect(zip[range] == drawing.bytes)
        #expect(zip.contains(Data(".pkdrawing".utf8)))
        #expect(!zip.contains(Data("encrypted_descriptor".utf8)))
        #expect(!zip.contains(Data("reserved_by_client_operation_id".utf8)))
        #expect(!zip.contains(Data(drawing.upload.reference.encryptedDescriptor.utf8)))
        let raw = try fixture.encryption.openForExport(
            drawing.upload.reference.encryptedDescriptor, requester: fixture.pair.alice.id
        )
        let descriptor = try #require(JSONSerialization.jsonObject(with: raw) as? DataExportFixture.Row)
        let key = try #require(descriptor["key"] as? String)
        #expect(!zip.contains(Data(key.utf8)))
    }

    @Test func changedFinalMediaByteStopsExportEvenWithFreshOuterHash() async throws {
        let fixture = DataExportFixture()
        let drawing = try Drawing(fixture)
        var damaged = drawing.upload.data
        damaged[damaged.count - 1] ^= 1
        let part = try drawing.part(fixture, bytes: damaged)
        await #expect(throws: DataExportServiceError.integrity) { try await fixture.download(part, files: 1) }
    }

    @Test func oneInvalidDescriptorDoesNotHideAnotherDrawing() async throws {
        let fixture = DataExportFixture()
        var damaged = try Drawing(fixture)
        damaged.row["encrypted_descriptor"] = try fixture.badSignature(damaged.row["encrypted_descriptor"])
        let good = try Drawing(fixture, byte: 0x53)
        let receipt = try await fixture.drawings(
            [damaged.row, good.row], files: [(damaged.path, damaged.upload.data), (good.path, good.upload.data)],
            split: false
        )
        let zip = try Data(contentsOf: #require(receipt.files.first))
        #expect(receipt.unavailable == 1)
        #expect(!receipt.needsRecovery)
        #expect(zip.contains(good.bytes))
        #expect(!zip.contains(damaged.bytes.prefix(128)))
        #expect(!zip.contains(Data("encrypted_descriptor".utf8)))
        #expect(zip.contains(Data("verification_failed".utf8)))
        #expect(zip.contains(Data("file_metadata".utf8)))
        #expect(zip.contains(Data("\"included\" : 1".utf8)))
        #expect(zip.contains(Data("\"left_out\" : 1".utf8)))
        var changed = damaged.upload.data
        changed[0] ^= 1
        let mismatch = try damaged.part(fixture, bytes: changed)
        await #expect(throws: DataExportServiceError.integrity) { try await fixture.download(mismatch, files: 1) }
    }

    enum Damage: CaseIterable, Sendable {
        case header, firstSegment, finalTag
    }

    @Test(arguments: [true, false], Damage.allCases)
    func failedMediaWithCorrectDigestLeavesNoPartialEntryOrDanglingLink(split: Bool, damage: Damage) async throws {
        let fixture = DataExportFixture()
        var damaged = try Drawing(fixture)
        let good = try Drawing(fixture, byte: 0x54)
        var bytes = damaged.upload.data
        switch damage {
        case .header: bytes[0] ^= 1
        case .firstSegment: bytes[64] ^= 1
        case .finalTag: bytes[bytes.count - 1] ^= 1
        }
        // Bind the descriptor to the exact bytes sent. Only the inner stream can fail authentication.
        let reference = damaged.upload.reference
        let descriptor = try fixture.encryption.openForExport(
            reference.encryptedDescriptor, requester: fixture.pair.alice.id
        )
        let digest = SHA256.hash(data: bytes).paeoniaHexString
        let binding = reference.item.binding(byteSize: bytes.count, sha256: digest, audience: .shared)
        damaged.row["sha256"] = digest
        damaged.row["encrypted_descriptor"] = try fixture.encryption.sealEphemeral(descriptor, for: binding)
        let receipt = try await fixture.drawings(
            [damaged.row, good.row], files: [(damaged.path, bytes), (good.path, good.upload.data)], split: split
        )
        let parts = try receipt.files.map { try Data(contentsOf: $0) }
        #expect(parts.count == (split ? 3 : 1))
        #expect(parts[0].contains(Data("unavailable.json".utf8)))
        #expect(parts[split ? 1 : 0].contains(Data("unavailable_fields".utf8)))
        #expect(parts[split ? 2 : 0].contains(good.bytes))
        let zip = parts.reduce(Data(), +)
        #expect(receipt.unavailable == 1)
        #expect(!receipt.needsRecovery)
        #expect(zip.contains(good.bytes))
        #expect(!zip.contains(damaged.bytes.prefix(128)))
        #expect(!zip.contains(Data((reference.item.id.encryptionID + ".pkdrawing").utf8)))
        #expect(zip.contains(Data("verification_failed".utf8)))
        #expect(zip.contains(Data("unavailable_fields".utf8)))
        #expect(zip.contains(Data("unavailable.json".utf8)))
        #expect(zip.contains(Data("\"included\" : 1".utf8)))
        #expect(zip.contains(Data("\"left_out\" : 1".utf8)))
    }

    @Test func lockedDrawingIsOmittedWithNoDanglingFilePath() async throws {
        let fixture = DataExportFixture()
        let drawing = try Drawing(fixture)
        let part = try drawing.part(fixture)
        fixture.encryption.lock()
        let receipt = try await fixture.download(part, files: 1)
        #expect(receipt.unavailable > 0)
        let zip = try Data(contentsOf: #require(receipt.files.first))
        #expect(!zip.contains(drawing.bytes))
        #expect(zip.contains(Data("unavailable.json".utf8)))
        #expect(!zip.contains(Data(drawing.path.utf8)))
        #expect(zip.contains(Data("\"included\" : 0".utf8)))
        #expect(!zip.contains(Data("encrypted_descriptor".utf8)))
    }

    @Test func refusesSharedDescriptorsReportSnapshotsAndForeignMedia() async throws {
        let fixture = DataExportFixture()
        let drawing = try Drawing(fixture)
        for (key, value) in [
            ("owner_user_id", fixture.pair.bob.id.encryptionID), ("bucket", "report-snapshots"),
            ("reserved_parent_id", UUID().encryptionID), ("reserved_by_client_operation_id", UUID().encryptionID),
            ("reservation_epoch_id", UUID().encryptionID), ("reservation_previous_epoch_id", UUID().encryptionID),
            ("reservation_device_id", UUID().encryptionID),
            ("byte_size", "untrusted"), ("sha256", String(repeating: "0", count: 64)),
            ("shared_encrypted_descriptor", drawing.upload.reference.encryptedDescriptor),
            ("couple_id", UUID().encryptionID), ("moderation_status", "removed"), ("storage_delete_status", "pending")
        ] {
            var wrong = drawing
            wrong.row[key] = value
            let part = try wrong.part(fixture)
            await #expect(throws: DataExportServiceError.integrity) { try await fixture.download(part, files: 1) }
        }
    }

    @Test(arguments: [true, false])
    func materializedDrawingBeforeAndAfterGrant(personal: Bool) throws {
        let fixture = DataExportFixture()
        let reader = try fixture.reader(workspace: DataExportWorkspace())
        let asset = UUID().encryptionID
        let revision = UUID().encryptionID
        let bounds = ContentBinding(
            personal ? "widget_draft_bounds" : "widget_bounds",
            object: asset, revision: asset, audience: personal ? .personal : .shared
        )
        let accessibility = ContentBinding(
            "media_description", object: revision, revision: fixture.revision.encryptionID,
            audience: personal ? .personal : .gated
        )
        let geometry = try JSONSerialization.data(withJSONObject: ["x": 21, "strokeCount": 7, "pointCount": 43])
        let sealed = try fixture.encryption.sealEphemeral(geometry, for: bounds)
        let description = try fixture.encryption.sealEphemeral(Data(fixture.marker.utf8), for: accessibility)
        var row: DataExportFixture.Row = [
            "author_user_id": fixture.userID, "id": revision, "payload_media_asset_id": asset,
            "bounds": ["sealed": sealed, "accessibilityText": description]
        ]
        let table = "widget_drawing_revisions"
        let clear = try reader.readable(row, table: table) { _ in Issue.record("Unexpected omission") }
        let restored = try #require(clear["bounds"] as? DataExportFixture.Row)
        #expect(restored["x"] as? Int == 21)
        #expect(restored["accessibilityText"] as? String == fixture.marker)
        #expect(clear["stroke_count"] as? Int == 7)
        #expect(clear["point_count"] as? Int == 43)
        row["bounds"] = ["sealed": try fixture.badSignature(sealed), "accessibilityText": description]
        var gaps = [DataExportGap]()
        let partial = try reader.readable(row, table: table) { gaps.append($0) }
        let remainder = try #require(partial["bounds"] as? DataExportFixture.Row)
        #expect(remainder["accessibilityText"] as? String == fixture.marker)
        #expect(remainder["x"] == nil && partial["point_count"] == nil && partial["stroke_count"] == nil)
        #expect(gaps.map(\.field) == ["bounds"])
        #expect(gaps.first?.reason == .verificationFailed)
        row["point_count"] = 43
        #expect(throws: DataExportServiceError.integrity) { try reader.readable(row, table: table) { _ in } }
        row["point_count"] = nil
        row["author_user_id"] = fixture.pair.bob.id.encryptionID
        #expect(throws: DataExportServiceError.integrity) { try reader.readable(row, table: table) { _ in } }
    }
}
