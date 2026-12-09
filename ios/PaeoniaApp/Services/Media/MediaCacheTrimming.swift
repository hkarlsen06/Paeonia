import Foundation
import Synchronization

/// Keeps a media download cache under a byte budget by removing the files used
/// longest ago. Every file in these caches is a copy of media the server holds: a
/// photo or video this phone sent is copied in only after its upload, and the outbox
/// keeps its own bytes. A removed file downloads again the next time it shows.
nonisolated enum MediaCacheTrimming {
    private struct TrimState {
        var writesSinceTrim = 0
        var lastTrimmedAt = Date.distantPast
    }

    private static let trimStates = Mutex<[URL: TrimState]>([:])
    /// Production caches use large budgets (hundreds of MB); throttle full-directory `stat()`
    /// scans to every 16 writes or 30 seconds while keeping small test budgets immediate.
    private static let throttledLimitThreshold = 10_000_000
    private static let writesPerTrim = 16
    private static let minTrimInterval: TimeInterval = 30
    /// Skip rewriting mtime metadata when the file was already touched recently.
    private static let markUsedCoalesceInterval: TimeInterval = 1_800

    /// Marks a cached file as just used, so trimming removes it last.
    static func markUsed(_ file: URL) {
        let now = Date()
        if let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           now.timeIntervalSince(modified) < markUsedCoalesceInterval {
            return
        }
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
    }

    static func trim(_ directory: URL, toBytes limit: Int) {
        if limit >= throttledLimitThreshold {
            let now = Date()
            let shouldTrim = trimStates.withLock { states in
                var state = states[directory] ?? TrimState()
                state.writesSinceTrim += 1
                if state.writesSinceTrim >= writesPerTrim
                    || now.timeIntervalSince(state.lastTrimmedAt) >= minTrimInterval {
                    state.writesSinceTrim = 0
                    state.lastTrimmedAt = now
                    states[directory] = state
                    return true
                }
                states[directory] = state
                return false
            }
            guard shouldTrim else { return }
        }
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
