import CoreGraphics
import Foundation

nonisolated struct WidgetPendingUploadSnapshot: Codable, Equatable, Sendable {
    let publicationID: UUID
    let contentHash: String
    let markedAt: Date
    var lastAttemptAt: Date?
    let canvasSide: Double
    let strokeCount: Int
    let pointCount: Int
    let boundsX: Double
    let boundsY: Double
    let boundsWidth: Double
    let boundsHeight: Double
    var accessibilityText: String?
    /// Where the upload got to, so a retry reuses its IDs. Nil until the
    /// first attempt starts.
    var progress: WidgetUploadProgress?
    /// The inviter's first drawing, made before any partner joined. It belongs to
    /// no couple, so an ended relationship's purge keeps it (`LocalPrivacyPurgeService`).
    var isFirstDay: Bool
    var uploadOwner: WidgetUploadOwner?

    init(
        contentHash: String,
        markedAt: Date,
        lastAttemptAt: Date?,
        payload: WidgetDrawingUploadPayload,
        isFirstDay: Bool = false
    ) {
        publicationID = payload.publicationID
        self.accessibilityText = payload.accessibilityText
        self.contentHash = contentHash
        self.markedAt = markedAt
        self.lastAttemptAt = lastAttemptAt
        self.isFirstDay = isFirstDay
        canvasSide = Double(payload.canvasSide)
        strokeCount = payload.strokeCount
        pointCount = payload.pointCount
        boundsX = Double(payload.bounds.origin.x)
        boundsY = Double(payload.bounds.origin.y)
        boundsWidth = Double(payload.bounds.width)
        boundsHeight = Double(payload.bounds.height)
    }

    func uploadPayload(with drawingData: Data) -> WidgetDrawingUploadPayload {
        WidgetDrawingUploadPayload(
            drawingData: drawingData,
            canvasSide: CGFloat(canvasSide),
            strokeCount: strokeCount,
            pointCount: pointCount,
            bounds: CGRect(
                x: boundsX,
                y: boundsY,
                width: boundsWidth,
                height: boundsHeight
            ),
            accessibilityText: accessibilityText,
            publicationID: publicationID
        )
    }
}

/// Tracks whether this device has a saved drawing whose upload hasn't been
/// confirmed on the server yet. While something is pending, a sync must not pull
/// a (possibly older) server revision over the newer un-sent local work.
///
/// Each send has its own identity, even when its bytes and description match an
/// earlier send. A late callback can change only the marker for its own send.
nonisolated final class WidgetPendingUploadStore: @unchecked Sendable {
    nonisolated static let shared = WidgetPendingUploadStore()
    /// Several service actors and store instances share the same defaults key.
    /// Keep their read, identity check and write in one critical section.
    private static let lock = NSLock()

    private let defaults: UserDefaults
    private let key: String
    private let retryDelay: TimeInterval

    init(
        defaults: UserDefaults? = nil,
        key: String = WidgetPendingPublication.storageKey,
        // Short enough that exiting a tunnel retries right away without leaving drawings stranded.
        retryDelay: TimeInterval = 3
    ) {
        self.defaults = defaults
            ?? UserDefaults(suiteName: PaeoniaAppGroup.identifier)
            ?? .standard
        self.key = key
        self.retryDelay = retryDelay
    }

    var hasPending: Bool {
        Self.lock.withLock { defaults.data(forKey: key) != nil }
    }

    var pendingSnapshot: WidgetPendingUploadSnapshot? {
        Self.lock.withLock { readSnapshotUnlocked() }
    }

    /// Keep a send from claiming the drawing between the ownership check and removal.
    func withPendingForReset(_ body: (WidgetPendingUploadSnapshot?) throws -> Void) throws {
        try Self.lock.withLock {
            let snapshot = readSnapshotUnlocked()
            if snapshot == nil, defaults.data(forKey: key) != nil {
                throw WidgetCanvasError.unclaimedPendingDrawing
            }
            try body(snapshot)
        }
    }

    private var migrationKey: String { key + ".sealed" }

    private func readSnapshotUnlocked() -> WidgetPendingUploadSnapshot? {
        guard let data = defaults.data(forKey: key) else {
            if !defaults.bool(forKey: migrationKey) { defaults.set(true, forKey: migrationKey) }
            return nil
        }

        if let marker = try? JSONDecoder().decode(WidgetPrivateUpload.self, from: data) {
            return try? marker.read(in: key)
        }
        // A pending drawing made by a previous build must remain retryable.
        guard !defaults.bool(forKey: migrationKey),
              let old = try? JSONDecoder().decode(WidgetPendingUploadSnapshot.self, from: data),
              (try? writeSnapshotUnlocked(old)) != nil else { return nil }
        return old
    }

    private func markerUnlocked() -> WidgetPrivateUpload? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(WidgetPrivateUpload.self, from: data)
    }

    private func writeSnapshotUnlocked(_ snapshot: WidgetPendingUploadSnapshot) throws {
        let marker = WidgetPrivateUpload(snapshot)
        let previous = markerUnlocked()
        let data = try JSONEncoder().encode(marker)
        do {
            try marker.save(snapshot, in: key)
            guard try marker.read(in: key) == snapshot else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            marker.remove(in: key)
            throw error
        }
        defaults.set(data, forKey: key)
        defaults.set(true, forKey: migrationKey)
        previous?.remove(in: key)
    }

    private func clearUnlocked() {
        markerUnlocked()?.remove(in: key)
        defaults.removeObject(forKey: key)
        defaults.set(true, forKey: migrationKey)
    }

    @discardableResult
    func markPending(
        _ payload: WidgetDrawingUploadPayload,
        contentHash: String,
        isFirstDay: Bool = false,
        uploadOwner: WidgetUploadOwner? = nil,
        at date: Date = Date()
    ) throws -> WidgetPendingUploadSnapshot? {
        var snapshot = WidgetPendingUploadSnapshot(
            contentHash: contentHash,
            markedAt: date,
            lastAttemptAt: date,
            payload: payload,
            isFirstDay: isFirstDay
        )
        snapshot.uploadOwner = uploadOwner
        return try Self.lock.withLock {
            // A marker whose sealed record is gone, say after a crash or a restore to a new phone,
            // can never be sent. Replace it, or no later drawing can be sent either. On a locked
            // phone the new record can't be written, so the old marker stays.
            let previous = readSnapshotUnlocked()
            // Re-marking a retry must retain its operations and retry clock.
            guard previous?.publicationID != payload.publicationID else { return previous }
            try writeSnapshotUnlocked(snapshot)
            return previous
        }
    }

    /// Stamp a welcome drawing at its first signed-in attempt. Since this
    /// marker also survives a restart, never adopt an ambiguous older send.
    func bindUpload(
        publicationID: UUID, identity: EncryptionIdentity, personal: Bool
    ) throws -> WidgetPendingUploadSnapshot {
        try Self.lock.withLock {
            guard var snapshot = readSnapshotUnlocked(), snapshot.publicationID == publicationID else {
                throw CancellationError()
            }
            let source = try snapshot.source(for: identity, personal: personal)
            if snapshot.uploadOwner != source || snapshot.isFirstDay != personal {
                snapshot.uploadOwner = source
                snapshot.isFirstDay = personal
                try writeSnapshotUnlocked(snapshot)
            }
            return snapshot
        }
    }

    func shouldRetry(_ snapshot: WidgetPendingUploadSnapshot, now: Date = Date()) -> Bool {
        guard let lastAttemptAt = snapshot.lastAttemptAt else {
            return true
        }

        return now.timeIntervalSince(lastAttemptAt) >= retryDelay
    }

    func recordAttempt(_ publicationID: UUID, at date: Date = Date()) {
        Self.lock.withLock {
            guard var snapshot = readSnapshotUnlocked(), snapshot.publicationID == publicationID else { return }
            snapshot.lastAttemptAt = date
            try? writeSnapshotUnlocked(snapshot)
        }
    }

    /// Saves (or, with nil, forgets) the upload progress, but only while the
    /// marker still belongs to this drawing.
    func saveProgress(_ progress: WidgetUploadProgress?, publicationID: UUID) {
        Self.lock.withLock {
            guard var snapshot = readSnapshotUnlocked(), snapshot.publicationID == publicationID else { return }
            snapshot.progress = progress
            try? writeSnapshotUnlocked(snapshot)
        }
    }

    func clearPending(_ publicationID: UUID) {
        Self.lock.withLock {
            if readSnapshotUnlocked()?.publicationID == publicationID {
                clearUnlocked()
            }
        }
    }

    /// Puts back `previous` (or clears the marker when there was none), but only
    /// while the marker still belongs to the drawing that replaced it.
    func restore(_ previous: WidgetPendingUploadSnapshot?, replacingPublicationID publicationID: UUID) {
        Self.lock.withLock {
            guard readSnapshotUnlocked()?.publicationID == publicationID else { return }
            if let previous { try? writeSnapshotUnlocked(previous) } else { clearUnlocked() }
        }
    }

    func clearAll() {
        Self.lock.withLock { clearUnlocked() }
    }
}
