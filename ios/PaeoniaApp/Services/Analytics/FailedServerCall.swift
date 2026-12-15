import Foundation

/// Only locally known function names and error categories may enter diagnostics.
/// A server or library can echo arguments, tokens or plaintext anywhere in a message.
nonisolated struct FailedServerCall: LocalizedError, Equatable {
    let kind: String
    let path: String
    let reason: String

    init?(kind: String, path: String, error: any Error) {
        guard ["query", "mutation", "action"].contains(kind),
              AnalyticsPolicy.functions.contains(path), !error.isCancellation else {
            return nil
        }
        if let error = error as? URLError, Self.offlineCodes.contains(error.code) {
            return nil
        }
        if case .server(code: PaeoniaConvexError.tooManyRequestsCode?, _) = error as? PaeoniaConvexError {
            return nil
        }
        self.kind = kind
        self.path = path
        switch error {
        case is PaeoniaConvexError, is URLError:
            reason = error.logDescription
        case is DecodingError:
            reason = "decoding"
        case is EncodingError:
            reason = "encoding"
        default:
            reason = "other"
        }
    }

    var errorDescription: String? {
        "\(kind) \(path) failed: \(reason)"
    }

    /// One issue per function and code. Without the fingerprint PostHog groups by
    /// the stack, which every server call shares.
    var properties: [String: Any] {
        [
            "function": path,
            "function_kind": kind,
            "convex_error": reason,
            "$exception_fingerprint": "\(kind) \(path) \(reason)",
        ]
    }

    private static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet,
        .networkConnectionLost,
        .dataNotAllowed,
        .internationalRoamingOff,
        .callIsActive,
    ]
}
