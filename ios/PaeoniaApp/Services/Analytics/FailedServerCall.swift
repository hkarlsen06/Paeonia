import Foundation

/// A server call that failed, as PostHog's error tracking sees it. It carries the
/// function's name, the error's code and the backend's message, never the call's
/// arguments, which can hold what a person wrote.
nonisolated struct FailedServerCall: LocalizedError, Equatable {
    let kind: String
    let path: String
    /// Names the failure without anything that differs between two calls, so
    /// PostHog files every failure of one function with one code as one issue.
    let reason: String
    /// The backend's message with every quoted part dropped, since the backend
    /// quotes a value it echoes back from the call.
    let message: String?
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
        switch error as? PaeoniaConvexError {
        case .server(code: nil, _):
            reason = "server system error"
            message = nil
        case let .server(code: _?, message: serverMessage):
            reason = error.logDescription
            message = serverMessage.replacing(/"[^"]*"/, with: "\"…\"")
        default:
            reason = error.logDescription
            message = nil
        }
        detail = error.logDescription
    }

    var errorDescription: String? {
        let summary = "\(kind) \(path) failed: \(reason)"
        return message.map { "\(summary): \($0)" } ?? summary
    }

    /// One issue per function and code. Without the fingerprint PostHog groups by
    /// the stack, which every server call shares.
    var properties: [String: Any] {
        [
            "function": path,
            "function_kind": kind,
            "convex_error": detail,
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
