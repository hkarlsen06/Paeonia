import Foundation

/// The local store would not open and the app replaced it with an empty one, as PostHog's
/// error tracking sees it. It carries the error's domain and code, and those of the errors
/// under it, never the message, which can name a file.
nonisolated struct LocalStoreOpenFailure: LocalizedError {
    /// Outermost error first, as "SwiftData.SwiftDataError 1 > NSCocoaErrorDomain 259 > NSSQLiteErrorDomain 26".
    let codes: String

    init(_ error: any Error) {
        let outer = error as NSError
        // SwiftData's error hides the Cocoa error it wraps from `NSError`, but its description
        // spells out every wrapped error. Only the codes are read from it, never the message.
        let described = "\(error)"
        let outerCode = Self.knownDomains.contains(outer.domain)
            ? "\(outer.domain) \(outer.code)" : "unknown"
        let nested = described.matches(of: /Domain=(\w+) Code=(-?[0-9]{1,8})\b/).compactMap { match -> String? in
            guard Self.knownDomains.contains(String(match.1)) else { return nil }
            return "\(match.1) \(match.2)"
        }
        let sqlite = described.matches(of: /NSSQLiteErrorDomain=([0-9]{1,8})\b/).map { "NSSQLiteErrorDomain \($0.1)" }
        codes = ([outerCode] + nested + sqlite).prefix(8).joined(separator: " > ")
    }

    private static let knownDomains: Set<String> = [
        "SwiftData.SwiftDataError", "NSCocoaErrorDomain", "NSPOSIXErrorDomain", "NSSQLiteErrorDomain"
    ]

    var errorDescription: String? {
        "The local store would not open and was replaced: \(codes)"
    }

    /// One issue per set of codes. Without the fingerprint PostHog groups by the stack,
    /// which every failure of the store shares.
    var properties: [String: Any] {
        ["$exception_fingerprint": "local store replaced \(codes)"]
    }
}
