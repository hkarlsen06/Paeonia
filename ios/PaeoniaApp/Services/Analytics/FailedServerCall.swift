import Foundation

/// A server call that failed, as PostHog's error tracking sees it. It carries the
/// function's name and the error's code, never the error's message or the
/// call's arguments, which can hold what a person wrote.
nonisolated struct FailedServerCall: LocalizedError, Equatable {
    let kind: String
    let path: String
    /// Names the failure without anything that differs between two calls, so
    /// PostHog files every failure of one function with one code as one issue.
    let reason: String
    /// `logDescription`, which keeps the Convex request id of a system error for
    /// looking the call up in the backend log.
    let detail: String

    /// Nil for a failure that only means the phone is offline or sent too much,
    /// which the app already waits out and retries.
    init?(kind: String, path: String, error: any Error) {
        if let error = error as? URLError, Self.offlineCodes.contains(error.code) {
            return nil
        }
        if case .server(code: PaeoniaConvexError.tooManyRequestsCode?, _) = error as? PaeoniaConvexError {
            return nil
        }
        self.kind = kind
        self.path = path
        if case .server(code: nil, _) = error as? PaeoniaConvexError {
            reason = "server system error"
        } else {
            reason = error.logDescription
        }
        detail = error.logDescription
    }

    var errorDescription: String? {
        "\(kind) \(path) failed: \(reason)"
    }

    var properties: [String: Any] {
        ["function": path, "function_kind": kind, "convex_error": detail]
    }

    private static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet,
        .networkConnectionLost,
        .dataNotAllowed,
        .internationalRoamingOff,
        .callIsActive,
    ]
}
