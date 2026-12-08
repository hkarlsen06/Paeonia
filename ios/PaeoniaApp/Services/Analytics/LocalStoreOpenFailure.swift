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
        codes = (
            ["\(outer.domain) \(outer.code)"]
                + described.matches(of: /Domain=(\w+) Code=(-?\d+)/).map { "\($0.1) \($0.2)" }
                + described.matches(of: /NSSQLiteErrorDomain=(\d+)/).map { "NSSQLiteErrorDomain \($0.1)" }
        ).joined(separator: " > ")
    }

    var errorDescription: String? {
        "The local store would not open and was replaced: \(codes)"
    }

    /// One issue per set of codes. Without the fingerprint PostHog groups by the stack,
    /// which every failure of the store shares.
    var properties: [String: Any] {
        ["$exception_fingerprint": "local store replaced \(codes)"]
    }
}
