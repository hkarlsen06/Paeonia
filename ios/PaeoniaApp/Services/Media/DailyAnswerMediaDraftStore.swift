import Foundation
import Synchronization

/// Stores the bytes of a picked-but-not-yet-sent answer photo (or voice note) in a
/// private app directory, keyed by the question instance. Keeping the bytes on disk
/// means a half-finished media answer survives closing the flow or relaunching the
/// app, and gives the upload the file to send. One staged file per instance, so
/// replacing the picked media overwrites cleanly.
nonisolated protocol DailyAnswerMediaDraftStoring: Sendable {
    func writeStagedMedia(_ data: Data, instanceID: UUID) throws
    func stagedMediaData(instanceID: UUID) -> Data?
    func removeStagedMedia(instanceID: UUID)
    func clearAll()
}

nonisolated final class FileDailyAnswerMediaDraftStore: @unchecked Sendable, DailyAnswerMediaDraftStoring {
    private static let cacheLimitBytes = 16 * 1_024 * 1_024
    private static let cache = Mutex<CacheState>(CacheState())

    private struct CacheKey: Hashable, Sendable {
        let directoryPath: String
        let instanceID: UUID
    }

    private struct CacheState: Sendable {
        var entries: [CacheKey: Data] = [:]
        var order: [CacheKey] = []
        var totalBytes = 0

        mutating func insert(_ data: Data, forKey key: CacheKey) {
            remove(key)
            guard data.count <= FileDailyAnswerMediaDraftStore.cacheLimitBytes else { return }
            while totalBytes + data.count > FileDailyAnswerMediaDraftStore.cacheLimitBytes, let oldest = order.first {
                remove(oldest)
            }
            entries[key] = data
            order.append(key)
            totalBytes += data.count
        }

        mutating func remove(_ key: CacheKey) {
            if let existing = entries.removeValue(forKey: key) {
                totalBytes -= existing.count
                order.removeAll { $0 == key }
            }
        }

        mutating func removeDirectory(_ directoryPath: String) {
            let matching = entries.keys.filter { $0.directoryPath == directoryPath }
            for key in matching {
                remove(key)
            }
        }
    }

    let directoryURL: URL
    private let normalizedDirectoryPath: String

    init(directoryURL: URL = FileDailyAnswerMediaDraftStore.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
        normalizedDirectoryPath = directoryURL.standardizedFileURL.path
    }

    static func live() -> FileDailyAnswerMediaDraftStore {
        FileDailyAnswerMediaDraftStore()
    }

    func writeStagedMedia(_ data: Data, instanceID: UUID) throws {
        let url = fileURL(for: instanceID)
        try AppStoragePrivacy.write(data, to: url)
        let key = CacheKey(directoryPath: normalizedDirectoryPath, instanceID: instanceID)
        Self.cache.withLock { $0.insert(data, forKey: key) }
    }

    func stagedMediaData(instanceID: UUID) -> Data? {
        let key = CacheKey(directoryPath: normalizedDirectoryPath, instanceID: instanceID)
        if let cached = Self.cache.withLock({ $0.entries[key] }) {
            return cached
        }
        guard let data = try? Data(contentsOf: fileURL(for: instanceID)) else { return nil }
        Self.cache.withLock { $0.insert(data, forKey: key) }
        return data
    }

    func removeStagedMedia(instanceID: UUID) {
        let key = CacheKey(directoryPath: normalizedDirectoryPath, instanceID: instanceID)
        Self.cache.withLock { $0.remove(key) }
        let url = fileURL(for: instanceID)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        try? FileManager.default.removeItem(at: url)
    }

    func clearAll() {
        Self.cache.withLock { $0.removeDirectory(normalizedDirectoryPath) }
        guard FileManager.default.fileExists(atPath: directoryURL.path) else {
            return
        }
        try? FileManager.default.removeItem(at: directoryURL)
    }

    private func fileURL(for instanceID: UUID) -> URL {
        directoryURL.appendingPathComponent(instanceID.uuidString.lowercased(), isDirectory: false)
    }

    static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DailyAnswerMediaDrafts", isDirectory: true)
    }
}
