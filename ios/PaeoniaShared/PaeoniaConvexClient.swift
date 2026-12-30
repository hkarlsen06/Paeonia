import Foundation
#if canImport(os)
import os
#endif
import Synchronization

extension Notification.Name {
    package nonisolated static let paeoniaOperationTimeAhead = Notification.Name("paeonia.operation.timeAhead")
}

/// Calls Convex functions over the HTTP API (`/api/query`, `/api/mutation`, `/api/action`).
///
/// Arguments and results share one JSON format:
/// snake_case keys come from each type's `CodingKeys`, and dates are ISO-8601
/// strings with fractional seconds. Reads are queries, writes are mutations, and
/// the few StoreKit calls are actions.
package nonisolated final class PaeoniaConvexClient: Sendable {
    package typealias TokenProvider = @Sendable () async throws -> String?

    package let encryption: PaeoniaEncryption
    package let deploymentURL: URL
    private let session: URLSession
    private let tokenProvider: TokenProvider

    #if canImport(os)
    private static let logger = Logger(subsystem: "no.paeonia.app", category: "Convex")
    #endif

    /// Told about each mutation or action that succeeds and each call that fails.
    /// The app sends these to PostHog (`PaeoniaAnalytics`). The widget leaves it unset.
    private static let callObserver = Mutex<(@Sendable (PaeoniaConvexCallOutcome) -> Void)?>(nil)

    package static func setCallObserver(_ observer: @escaping @Sendable (PaeoniaConvexCallOutcome) -> Void) {
        callObserver.withLock { $0 = observer }
    }

    package init(
        deploymentURL: URL,
        session: URLSession = .paeonia,
        encryption: PaeoniaEncryption = .shared,
        tokenProvider: @escaping TokenProvider
    ) {
        self.encryption = encryption
        self.deploymentURL = deploymentURL
        self.session = session
        self.tokenProvider = tokenProvider
    }

    /// One-shot read of a Convex query function (`POST /api/query`).
    @concurrent
    package func query<Result: Decodable & Sendable>(
        _ path: String,
        args: some Encodable & Sendable = PaeoniaConvexNoArgs()
    ) async throws -> Result {
        try await call(kind: "query", path: path, args: args)
    }

    @_disfavoredOverload
    package func query<Result: Decodable>(
        _ path: String,
        args: some Encodable = PaeoniaConvexNoArgs()
    ) async throws -> Result {
        try await call(kind: "query", path: path, args: args)
    }

    @concurrent
    package func mutation<Result: Decodable & Sendable>(
        _ path: String,
        args: some Encodable & Sendable = PaeoniaConvexNoArgs()
    ) async throws -> Result {
        try await call(kind: "mutation", path: path, args: args)
    }

    @_disfavoredOverload
    package func mutation<Result: Decodable>(
        _ path: String,
        args: some Encodable = PaeoniaConvexNoArgs()
    ) async throws -> Result {
        try await call(kind: "mutation", path: path, args: args)
    }

    @concurrent
    package func mutation(_ path: String, args: some Encodable & Sendable = PaeoniaConvexNoArgs()) async throws {
        let _: PaeoniaConvexIgnoredResult = try await call(kind: "mutation", path: path, args: args)
    }

    @_disfavoredOverload
    package func mutation(_ path: String, args: some Encodable = PaeoniaConvexNoArgs()) async throws {
        let _: PaeoniaConvexIgnoredResult = try await call(kind: "mutation", path: path, args: args)
    }

    @concurrent
    package func action<Result: Decodable & Sendable>(
        _ path: String,
        args: some Encodable & Sendable = PaeoniaConvexNoArgs()
    ) async throws -> Result {
        try await call(kind: "action", path: path, args: args)
    }

    @_disfavoredOverload
    package func action<Result: Decodable>(
        _ path: String,
        args: some Encodable = PaeoniaConvexNoArgs()
    ) async throws -> Result {
        try await call(kind: "action", path: path, args: args)
    }

    /// Uploads bytes to a Convex storage upload URL and returns the storage id
    /// that `media:finalize_media_upload` expects as `p_storage_id`.
    package func upload(_ data: Data, contentType: String, to uploadURL: URL) async throws -> String {
        try await upload(.bytes(data), contentType: contentType, to: uploadURL)
    }

    package func upload(fromFile url: URL, contentType: String, to uploadURL: URL) async throws -> String {
        try await upload(.file(url), contentType: contentType, to: uploadURL)
    }

    private enum UploadSource: Sendable {
        case bytes(Data)
        case file(URL)
    }

    private func upload(_ source: UploadSource, contentType: String, to uploadURL: URL) async throws -> String {
        let generation = try await confirmedGeneration()
        try checkPendingIdentity()
        guard !encryption.isOffline else { throw ContentProtectionError.locked }
        let byteCount = switch source {
        case let .bytes(data): data.count
        case let .file(url): try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        }
        var request = URLRequest(url: uploadURL)
        request.httpMethod = "POST"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30
        let deadline = Self.uploadDeadline(forByteCount: byteCount)
        let (body, response): (Data, URLResponse) = try await Self.withDeadline(deadline) { [self, request] in
            try checkAccess(generation: generation)
            switch source {
            case let .bytes(data): return try await session.upload(for: request, from: data)
            case let .file(url): return try await session.upload(for: request, fromFile: url)
            }
        }
        guard generation == encryption.accessGeneration else { throw ContentProtectionError.revoked }
        try Self.requireSuccessStatus(response, body: body)
        return try Self.decoder.decode(UploadResponse.self, from: body).storageId
    }

    /// The storage id in the server's answer to an upload that iOS sent for the app.
    package static func storageID(in reply: Data) -> String? {
        (try? decoder.decode(UploadResponse.self, from: reply))?.storageId
    }

    /// Give a large video enough time at 32 KB/s even if the connection never goes idle.
    static func uploadDeadline(forByteCount byteCount: Int) -> Duration {
        max(.seconds(45), .seconds(Int64(max(0, byteCount)) / 32_000 + 30))
    }

    private func checkAccess(generation: UInt64) throws {
        guard generation == encryption.accessGeneration else { throw ContentProtectionError.revoked }
        try checkPendingIdentity()
    }

    private func confirmedGeneration() async throws -> UInt64 {
        guard let check = encryption.pendingConfirmation else { return encryption.accessGeneration }
        return try await encryption.confirmedGeneration(for: check)
    }

    private func checkPendingIdentity() throws {
        try Task.checkCancellation()
        if let expected = PaeoniaEncryption.pendingIdentity, try encryption.requireOnlineIdentity() != expected {
            throw ContentProtectionError.revoked
        }
    }

    private func call<Result: Decodable>(
        kind: String,
        path: String,
        args: some Encodable
    ) async throws -> Result {
        // The check itself must not wait for its own answer.
        let availableOffline = ContentWire.availableDuringOfflineRead(path)
        let generation = if availableOffline { encryption.accessGeneration } else { try await confirmedGeneration() }
        let start = ContinuousClock.now
        guard !encryption.isOffline || availableOffline else { throw ContentProtectionError.locked }
        try checkPendingIdentity()
        do {
            var request = URLRequest(
                url: deploymentURL.appending(path: "api/\(kind)"),
                cachePolicy: .reloadIgnoringLocalAndRemoteCacheData
            )
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let token = try await token(for: path) {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            guard encryption.accessGeneration == generation else { throw ContentProtectionError.revoked }
            let raw = try Self.encoder.encode(RequestBody(path: path, args: args, format: "json"))

            request.httpBody = try await Self.sealRequest(raw, path: path, encryption: encryption)
            let (body, response) = try await send(request, kind: kind, since: start, generation: generation)
            guard encryption.accessGeneration == generation else { throw ContentProtectionError.revoked }
            try Self.requireSuccessStatus(response, body: body)

            let decoded = try await Self.openResponse(body, path: path, encryption: encryption)
            return try decodeResponse(decoded, kind: kind, path: path, generation: generation)
        } catch {
            #if canImport(os)
            Self.logger.error("""
                \(kind, privacy: .public) \(path, privacy: .public) failed after \
                \(Self.milliseconds(since: start), privacy: .public) ms: \(error.logDescription, privacy: .public)
                """)
            #endif
            if !error.isCancellation {
                Self.callObserver.withLock { $0 }?(.failed(kind: kind, path: path, error: error))
            }
            throw error
        }
    }
}

nonisolated extension PaeoniaConvexClient {
    /// Sends one HTTP call within its total budget. Read-only queries get one quick retry
    /// on a transient socket drop or stale-connection timeout so a brief tunnel hiccup
    /// recovers without waiting 20 seconds or surfacing a failure banner.
    private func send(
        _ baseRequest: URLRequest,
        kind: String,
        since start: ContinuousClock.Instant,
        generation: UInt64
    ) async throws -> (Data, URLResponse) {
        let maxAttempts = kind == "query" ? 2 : 1
        var attempt = 1
        while true {
            var request = baseRequest
            let remaining = try Self.remainingTime(forKind: kind, since: start)
            let attemptTimeout = (kind == "query" && attempt == 1) ? min(remaining, 10) : remaining
            request.timeoutInterval = attemptTimeout
            do {
                // URLSession resets its idle timer for every chunk. Keep an absolute deadline too.
                return try await Self.withDeadline(.seconds(attemptTimeout)) { [self, request] in
                    // A lock during backoff invalidates the bearer token and reader proof for this attempt.
                    try checkAccess(generation: generation)
                    return try await session.data(for: request)
                }
            } catch {
                guard attempt < maxAttempts,
                      Self.isRetryableTransientError(error),
                      (try? Self.remainingTime(forKind: kind, since: start)) ?? 0 > 2
                else {
                    throw error
                }
                try await Task.sleep(for: .milliseconds(350))
                attempt += 1
            }
        }
    }

    /// Transient socket/connection errors where a fresh connection attempt is likely to succeed
    /// once a momentary cellular blip passes. `.notConnectedToInternet` is excluded because
    /// retrying 350 ms later while offline only adds latency.
    package static func isRetryableTransientError(_ error: any Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .networkConnectionLost, .timedOut, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed:
            return true
        default:
            return false
        }
    }

    @concurrent
    private static func sealRequest(_ raw: Data, path: String, encryption: PaeoniaEncryption) async throws -> Data {
        try ContentWire.request(raw, path: path, encryption: encryption)
    }

    @concurrent
    private static func openResponse(_ body: Data, path: String, encryption: PaeoniaEncryption) async throws -> Data {
        try ContentWire.response(body, path: path, encryption: encryption)
    }

    private func decodeResponse<Result: Decodable>(
        _ decoded: Data, kind: String, path: String, generation: UInt64
    ) throws -> Result {
        guard encryption.accessGeneration == generation else { throw ContentProtectionError.revoked }
        let envelope = try Self.decoder.decode(ResponseEnvelope<Result>.self, from: decoded)
        guard encryption.accessGeneration == generation else { throw ContentProtectionError.revoked }
        switch envelope.status {
        case "success":
            if kind != "query" {
                Self.callObserver.withLock { $0 }?(.wrote(path: path))
            }
            guard let value = envelope.value else {
                // `null` results decode only into optional or ignored result types.
                return try Self.decoder.decode(Result.self, from: Data("null".utf8))
            }
            return value
        default:
            if kind == "mutation", envelope.errorData?.code == "55P03",
               envelope.errorData?.message == "operation time is ahead" {
                NotificationCenter.default.post(name: .paeoniaOperationTimeAhead, object: self)
                // The device sees its own timestamp as current. Stop automatic retries.
                if PaeoniaEncryption.pendingIdentity != nil { throw DeliveryUnconfirmed() }
            }
            throw PaeoniaConvexError.server(
                code: envelope.errorData?.code,
                message: envelope.errorData?.message ?? envelope.errorMessage ?? "Unknown error"
            )
        }
    }

    /// Logs a slow token so a call stuck before it reaches the network shows up.
    private func token(for path: String) async throws -> String? {
        let start = ContinuousClock.now
        let token = try await Self.withDeadline(.seconds(10), operation: tokenProvider)
        let milliseconds = Self.milliseconds(since: start)
        if milliseconds > 2_000 {
            #if canImport(os)
            Self.logger.notice("Token for \(path, privacy: .public) took \(milliseconds, privacy: .public) ms")
            #endif
        }
        return token
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        Int(start.duration(to: .now) / .milliseconds(1))
    }

    /// Seconds a function call may wait for the server before it fails with
    /// `URLError.timedOut`. Queries and mutations finish in well under a second
    /// on the server, so 20 seconds only cuts off a stalled connection instead
    /// of leaving a spinner up for a minute. Actions call Apple and Clerk, so
    /// they keep the 60-second system default. Uploads use a size-based deadline.
    package static func timeoutInterval(forKind kind: String) -> TimeInterval {
        kind == "action" ? 60 : 20
    }

    private static func requireSuccessStatus(_ response: URLResponse, body: Data) throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else {
            return
        }
        // Function errors arrive as a JSON envelope, which `call` turns into
        // `.server`. Anything else is a transport failure.
        if (try? decoder.decode(ResponseEnvelope<PaeoniaConvexIgnoredResult>.self, from: body)) != nil {
            return
        }
        if http.statusCode == 401 {
            throw PaeoniaConvexError.notAuthenticated
        }
        throw PaeoniaConvexError.http(
            status: http.statusCode,
            body: String(bytes: body.prefix(2_048), encoding: .utf8) ?? ""
        )
    }

    package static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatISO8601(date))
        }
        return encoder
    }()

    package static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = parseISO8601(string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid date format: \(string)"
            )
        }
        return decoder
    }()

    private struct RequestBody<Args: Encodable>: Encodable {
        let path: String
        let args: Args
        let format: String
    }

    private struct ResponseEnvelope<Value: Decodable>: Decodable {
        let status: String
        let value: Value?
        let errorMessage: String?
        let errorData: ErrorData?
    }

    private struct ErrorData: Decodable {
        let code: String?
        let message: String?
    }

    private struct UploadResponse: Decodable {
        let storageId: String
    }
}

/// What `PaeoniaConvexClient` tells its call observer.
package nonisolated enum PaeoniaConvexCallOutcome: Sendable {
    /// A mutation or action succeeded.
    case wrote(path: String)
    /// A query, mutation or action failed. A cancelled call is not a failure and is left out.
    case failed(kind: String, path: String, error: any Error)
}

/// Empty argument object for functions that take no arguments.
nonisolated struct PaeoniaConvexNoArgs: Encodable, Sendable {}

/// Result type for calls whose return value is not needed.
package nonisolated struct PaeoniaConvexIgnoredResult: Decodable, Sendable {
    package init(from decoder: Decoder) throws {}
}

nonisolated extension Error {
    /// Whether the error only means the work was cancelled, such as a superseded
    /// reload or a screen that went away. It is not a real failure, so callers
    /// swallow it instead of showing an error. Foundation reports a cancelled
    /// URLSession task as `URLError.cancelled` (-999) rather than Swift's
    /// `CancellationError`, so both count. See the `.task(id:)` note in docs/ios/architecture.md.
    package var isCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }
}

package nonisolated enum PaeoniaConvexError: Error, Equatable, CustomStringConvertible {
    case notAuthenticated
    /// A function threw. `code` is the SQLSTATE-style code the backend kept
    /// from the Supabase era, and `message` is the exact backend message.
    case server(code: String?, message: String)
    case http(status: Int, body: String)

    /// The SQLSTATE code the backend returns when the user has no access, such as a
    /// lapsed subscription, a missing sign-in or a rule about who may act.
    package static let accessDeniedCode = "42501"

    fileprivate static let logCodes: Set<String> = [
        "22001", "22007", "22023", "22P02", "23503", "23505", "23514", "40001", "42501",
        "53300", "54000", "55000", "55P03", "P0001", "P0002", "P0003", "XX000"
    ]
    /// The code the backend returns when this person sent too much at once. A rate
    /// limit gives the call back after a wait, so a write that gets it keeps retrying.
    package static let tooManyRequestsCode = "53300"

    /// Right after pairing, the partner's phone still has to wrap their personal photo or
    /// first drawing for the couple (`mediaNotSharedYet` in the backend). Asking again
    /// shortly works, so this is never a lasting miss or a loss of access.
    package static let mediaNotSharedYet = PaeoniaConvexError.server(code: "55000", message: "media is not shared yet")

    /// The server cleared away an uploaded file that nothing claimed in time (`finalize_media_upload`).
    package static let storedFileMissing = PaeoniaConvexError.server(
        code: "22023", message: "reserved storage object was not found"
    )

    /// The server took this operation ID earlier, with another request (`runClientOperation` in the backend).
    package static let operationTaken = PaeoniaConvexError.server(
        code: "23505", message: "client operation replay hash mismatch"
    )

    package var description: String {
        switch self {
        case .notAuthenticated:
            "PaeoniaConvexError.notAuthenticated"
        case let .server(code, message):
            "PaeoniaConvexError.server(code: \(code ?? "nil"), message: \(message))"
        case let .http(status, body):
            "PaeoniaConvexError.http(status: \(status), body: \(body))"
        }
    }
}

nonisolated extension Error {
    /// Describes the error for the device log without user content or tokens,
    /// so it can be logged as public. Servers can echo arguments even on system errors.
    package var logDescription: String {
        if isCancellation {
            return "cancelled"
        }
        if let error = self as? PaeoniaConvexError {
            switch error {
            case .notAuthenticated:
                return "notAuthenticated"
            case let .server(code?, _) where PaeoniaConvexError.logCodes.contains(code):
                return "server \(code)"
            case .server:
                return "server"
            case let .http(status, _):
                return "http \(status)"
            }
        }
        if let error = self as? URLError {
            return "url \(error.code.rawValue)"
        }
        return String(describing: type(of: self))
    }
}
