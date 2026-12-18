import CoreGraphics
import Foundation
import Testing
@testable import PaeoniaApp

struct WidgetUploadPrivacyTests {
    private let marker = "PRIVATE-OUTBOX-7522"

    @Test func oldRetryMigratesAndWidgetOnlySeesPendingAndFirstDay() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let store = WidgetPendingUploadStore(defaults: defaults)
        defer {
            store.clearAll()
            defaults.removePersistentDomain(forName: suite)
        }
        let upload = WidgetDrawingUploadPayload(
            drawingData: Data(marker.utf8), canvasSide: 256, strokeCount: 3, pointCount: 12,
            bounds: .zero, accessibilityText: marker
        )
        let original = WidgetPendingUploadSnapshot(
            contentHash: marker, markedAt: .now, lastAttemptAt: nil, payload: upload, isFirstDay: true
        )
        let key = WidgetPendingPublication.storageKey
        defaults.set(try JSONEncoder().encode(original), forKey: key)
        #expect(store.pendingSnapshot == original)
        let bytes = try #require(defaults.data(forKey: key))
        #expect(!bytes.contains(Data(marker.utf8)))
        let fields = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(Set(fields.keys) == ["isFirstDay", "recordID"])
        #expect(WidgetPendingPublication.keepsFirstDayDrawing(in: defaults))
        #expect(!WidgetPendingPublication.canPublishRemoteDrawing(in: defaults))
        #expect(WidgetPendingUploadStore(defaults: defaults).pendingSnapshot == original)
        var change = fields
        change["isFirstDay"] = false
        defaults.set(try JSONSerialization.data(withJSONObject: change), forKey: key)
        #expect(store.pendingSnapshot == nil)
        defaults.set(bytes, forKey: key)
        store.clearPending(upload.publicationID)
        #expect(WidgetPendingPublication.canPublishRemoteDrawing(in: defaults))
        defaults.set(bytes, forKey: key)
        #expect(store.pendingSnapshot == nil)
        defaults.set(try JSONEncoder().encode(original), forKey: key)
        #expect(store.pendingSnapshot == nil)
    }

    @Test func signingInThenClearingTheWelcomeDraftPreservesTheFirstDayUpload() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let source = WidgetPendingUploadStore(defaults: defaults, key: "welcome")
        let destination = WidgetPendingUploadStore(defaults: defaults)
        defer {
            source.clearAll()
            destination.clearAll()
            defaults.removePersistentDomain(forName: suite)
        }
        let payload = WidgetDrawingUploadPayload(
            drawingData: Data(marker.utf8), canvasSide: 256, strokeCount: 3, pointCount: 12,
            bounds: .zero, accessibilityText: marker
        )
        try source.markPending(payload, contentHash: marker, isFirstDay: true)
        try destination.markPending(payload, contentHash: marker, isFirstDay: true)
        source.clearAll()
        #expect(destination.pendingSnapshot?.publicationID == payload.publicationID)
        #expect(destination.pendingSnapshot?.accessibilityText == marker)
        let key = WidgetPendingPublication.storageKey
        defaults.set(defaults.data(forKey: key), forKey: "welcome")
        #expect(source.pendingSnapshot == nil)
        // Replacing a marker it can't read leaves the signed-in upload alone.
        try source.markPending(payload, contentHash: marker)
        source.clearAll()
        #expect(destination.pendingSnapshot?.publicationID == payload.publicationID)
    }

    /// A crash before the app's own defaults reach disk, or a restore to a new phone, can lose
    /// the sealed record while the marker stays. The next send must replace it, not fail forever.
    @Test func aSendReplacesAMarkerWhoseRecordIsGone() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let store = WidgetPendingUploadStore(defaults: defaults)
        defer {
            store.clearAll()
            defaults.removePersistentDomain(forName: suite)
        }
        func drawing() -> WidgetDrawingUploadPayload {
            WidgetDrawingUploadPayload(
                drawingData: Data(marker.utf8), canvasSide: 256, strokeCount: 3, pointCount: 12,
                bounds: .zero, accessibilityText: marker
            )
        }
        try store.markPending(drawing(), contentHash: marker)
        let key = WidgetPendingPublication.storageKey
        let bytes = try #require(defaults.data(forKey: key))
        let fields = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let recordID = try #require(fields["recordID"] as? String)
        UserDefaults.standard.removeObject(forKey: "paeonia.widget.privateUpload.1.\(key).\(recordID)")
        #expect(store.hasPending && store.pendingSnapshot == nil)

        let next = drawing()
        try store.markPending(next, contentHash: marker)
        #expect(store.pendingSnapshot?.publicationID == next.publicationID)
    }

    @Test func legacyCallNamesAreRemovedWithoutDroppingThePartnerId() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        for key in ["paeonia.calls.partner", "paeonia.calls.lastRing"] {
            defaults.set(["user_id": id.uuidString, "name": marker], forKey: key)
        }
        CallPartnerCache.removeLegacyNames(in: defaults)
        #expect(!String(describing: defaults.persistentDomain(forName: suite)).contains(marker))
        #expect(defaults.string(forKey: "paeonia.calls.partner") == id.uuidString)
        #expect(defaults.string(forKey: "paeonia.calls.lastRing") == id.uuidString)
    }
}
