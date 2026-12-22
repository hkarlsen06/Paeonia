import Foundation

/// One unfinished drawing per person and relationship. Keying by couple means a
/// draft that holds an ex-partner's strokes is never shown to a new couple.
nonisolated struct WidgetDrawingDraftKey: Hashable, Sendable {
    enum Slot: Hashable, Sendable {
        /// What is on the canvas and not sent yet.
        case canvas
        /// Unsent work that a new drawing from the partner replaced on the
        /// canvas. Kept until the person brings it back or deletes it.
        case setAside
    }

    let ownerUserID: UUID
    let coupleID: UUID
    var slot: Slot = .canvas
}

/// Local storage for an unfinished PencilKit drawing. The bytes remain the
/// canonical `PKDrawing.dataRepresentation()` so restoring a draft does not
/// introduce a second stroke format.
@MainActor
protocol WidgetDrawingDraftStoring: AnyObject, Sendable {
    func saveDraft(_ data: Data, base: String, description: String, for key: WidgetDrawingDraftKey) throws
    func hasRetainedDraft(for key: WidgetDrawingDraftKey) -> Bool
    func description(for key: WidgetDrawingDraftKey) -> String?
    func draft(for key: WidgetDrawingDraftKey) -> Data?
    /// False when there is a draft that can't be read now, as while the phone is locked.
    /// `draft(for:)` is nil then too, so nothing may replace or remove it.
    func canReadDraft(for key: WidgetDrawingDraftKey) -> Bool
    func removeDraft(for key: WidgetDrawingDraftKey)
    func clearDraft(for ownerUserID: UUID)
    func purgeGeneration(for ownerUserID: UUID) -> Int
    func draftBase(for key: WidgetDrawingDraftKey) -> String?
}

extension WidgetDrawingDraftStoring {
    func canReadDraft(for _: WidgetDrawingDraftKey) -> Bool { true }
}

@MainActor
final class FileWidgetDrawingDraftStore: WidgetDrawingDraftStoring {
    static let shared = FileWidgetDrawingDraftStore()
    private static var mutationVersion: UInt64 = 0

    private let directoryURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var purgeGenerations: [UUID: Int] = [:]
    private struct RetainedDraft: Codable {
        let data: Data
        let base: String
        let description: String
    }
    /// Drafts whose disk write failed and are still awaiting retry.
    private var retainedDrafts: [WidgetDrawingDraftKey: RetainedDraft] = [:]
    /// Read-through cache of persisted drafts, cleared on remove/clear/purge and whenever
    /// any other `FileWidgetDrawingDraftStore` mutates disk storage.
    private var cachedSnapshots: [WidgetDrawingDraftKey: RetainedDraft?] = [:]
    private var cacheVersion: UInt64 = FileWidgetDrawingDraftStore.mutationVersion

    func hasRetainedDraft(for key: WidgetDrawingDraftKey) -> Bool { retainedDrafts[key] != nil }

    func saveDraft(_ data: Data, base: String, description: String, for key: WidgetDrawingDraftKey) throws {
        syncCacheVersion()
        // Keep all fields together until the file is safe. This copy also survives
        // closing the canvas, and the existing privacy purge removes it.
        let snapshot = RetainedDraft(data: data, base: base, description: description)
        retainedDrafts[key] = snapshot
        try AppStoragePrivacy.write(encoder.encode(snapshot), to: fileURL(for: key), complete: true)
        retainedDrafts[key] = nil
        Self.mutationVersion &+= 1
        cacheVersion = Self.mutationVersion
        cachedSnapshots[key] = snapshot
    }

    init(directoryURL: URL = FileWidgetDrawingDraftStore.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
    }

    private func syncCacheVersion() {
        if cacheVersion != Self.mutationVersion {
            cachedSnapshots.removeAll()
            cacheVersion = Self.mutationVersion
        }
    }

    private func snapshot(for key: WidgetDrawingDraftKey) -> RetainedDraft? {
        if let retained = retainedDrafts[key] { return retained }
        syncCacheVersion()
        if let cached = cachedSnapshots[key] { return cached }
        let url = fileURL(for: key)
        guard let data = try? Data(contentsOf: url) else {
            // A file that is there but can't be read, as while the phone is locked, holds a
            // draft. Remembering "no draft" would hide it after the phone unlocks.
            if !FileManager.default.fileExists(atPath: url.path) { cachedSnapshots[key] = .some(nil) }
            return nil
        }
        let decoded = try? decoder.decode(RetainedDraft.self, from: data)
        cachedSnapshots[key] = .some(decoded)
        return decoded
    }

    func canReadDraft(for key: WidgetDrawingDraftKey) -> Bool {
        snapshot(for: key) != nil || cachedSnapshots[key] != nil
    }

    func description(for key: WidgetDrawingDraftKey) -> String? { snapshot(for: key)?.description }
    func draft(for key: WidgetDrawingDraftKey) -> Data? { snapshot(for: key)?.data }
    func draftBase(for key: WidgetDrawingDraftKey) -> String? { snapshot(for: key)?.base }

    func removeDraft(for key: WidgetDrawingDraftKey) {
        syncCacheVersion()
        retainedDrafts[key] = nil
        try? FileManager.default.removeItem(at: fileURL(for: key))
        Self.mutationVersion &+= 1
        cacheVersion = Self.mutationVersion
        cachedSnapshots[key] = .some(nil)
    }

    func clearDraft(for ownerUserID: UUID) {
        syncCacheVersion()
        purgeGenerations[ownerUserID, default: 0] += 1
        retainedDrafts = retainedDrafts.filter { $0.key.ownerUserID != ownerUserID }
        try? FileManager.default.removeItem(at: ownerDirectoryURL(for: ownerUserID))
        Self.mutationVersion &+= 1
        cacheVersion = Self.mutationVersion
        cachedSnapshots = cachedSnapshots.filter { $0.key.ownerUserID != ownerUserID }
    }

    func purgeGeneration(for ownerUserID: UUID) -> Int {
        purgeGenerations[ownerUserID, default: 0]
    }

    nonisolated private func ownerDirectoryURL(for ownerUserID: UUID) -> URL {
        directoryURL.appendingPathComponent(ownerUserID.uuidString.lowercased(), isDirectory: true)
    }

    nonisolated private func fileURL(for key: WidgetDrawingDraftKey) -> URL {
        let suffix = key.slot == .setAside ? "-set-aside" : ""
        return ownerDirectoryURL(for: key.ownerUserID).appendingPathComponent(
            "\(key.coupleID.uuidString.lowercased())\(suffix).drawing",
            isDirectory: false
        )
    }

    nonisolated static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WidgetDrawingDrafts", isDirectory: true)
    }
}
