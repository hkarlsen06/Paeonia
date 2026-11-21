import Foundation

/// Keeps a media download cache under a byte budget by removing the files used
/// longest ago. Every file in these caches is a copy of media the server holds: a
/// photo or video this phone sent is copied in only after its upload, and the outbox
/// keeps its own bytes. A removed file downloads again the next time it shows.
nonisolated enum MediaCacheTrimming {
    /// Marks a cached file as just used, so trimming removes it last.
    static func markUsed(_ file: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
    }

    static func trim(_ directory: URL, toBytes limit: Int) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys)
        ) else { return }
        let files = urls.compactMap { url -> CachedFile? in
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            return CachedFile(url: url, usedAt: values.contentModificationDate ?? .distantPast,
                              bytes: values.totalFileAllocatedSize ?? 0)
        }
        var total = files.reduce(0) { $0 + $1.bytes }
        for file in files.sorted(by: { $0.usedAt < $1.usedAt }) where total > limit {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.bytes
        }
    }

    private struct CachedFile {
        let url: URL
        let usedAt: Date
        let bytes: Int
    }
}
