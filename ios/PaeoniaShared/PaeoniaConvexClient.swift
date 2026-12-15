import Foundation
import os
import Synchronization

/// Calls Convex functions over the HTTP API (`/api/query`, `/api/mutation`, `/api/action`).
///
/// Arguments and results use the same JSON conventions the Supabase RPCs used:
/// snake_case keys come from each type's `CodingKeys`, and dates are ISO-8601
/// strings with fractional seconds. Reads are queries, writes are mutations, and
/// the few StoreKit calls are actions.
nonisolated final class PaeoniaConvexClient: Sendable {
    typealias TokenProvider = @Sendable () async throws -> String?

    private let deploymentURL: URL
    private let session: URLSession
    private let tokenProvider: TokenProvider

    private static let logger = Logger(subsystem: "no.paeonia.app", category: "Convex")

    /// Told about each mutation or action that succeeds and each call that fails.
    /// The app sends these to PostHog (`PaeoniaAnalytics`). The widget leaves it unset.
    private static let callObserver = Mutex<(@Sendable (PaeoniaConvexCallOutcome) -> Void)?>(nil)

    static func setCallObserver(_ observer: @escaping @Sendable (PaeoniaConvexCallOutcome) -> Void) {
        callObserver.withLock { $0 = observer }
    }

    init(
        deploymentURL: URL,
        session: URLSession = .paeonia,
        tokenProvider: @escaping TokenProvider
    ) {
        self.deploymentURL = deploymentURL
        self.session = session
        self.tokenProvider = tokenProvider
    }

    /// One-shot read of a Convex query function (`POST /api/query`).
    func query<Result: Decodable>(
        _ path: String,
        args: some Encodable = PaeoniaConvexNoArgs()
    ) async throws -> Result {
        try await call(kind: "query", path: path, args: args)
    }

    func mutation<Result: Decodable>(
        _ path: String,
        args: some Encodable = PaeoniaConvexNoArgs()
    ) async throws -> Result {
        try await call(kind: "mutation", path: path, args: args)
    }

    func mutation(_ path: String, args: some Encodable = PaeoniaConvexNoArgs()) async throws {
        let _: PaeoniaConvexIgnoredResult = try await call(kind: "mutation", path: path, args: args)
    }

    func action<Result: Decodable>(
        _ path: String,
        args: some Encodable = PaeoniaConvexNoArgs()
    ) async throws -> Result {
        try await call(kind: "action", path: path, args: args)
    }

    /// Uploads bytes to a Convex storage upload URL and returns the storage id
    /// that `media:finalize_media_upload` expects as `p_storage_id`.
    func upload(_ data: Data, contentType: String, to uploadURL: URL) async throws -> String {
        var request = URLRequest(url: uploadURL)
        request.httpMethod = "POST"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30
        let deadline = Self.uploadDeadline(forByteCount: data.count)
        let (body, response) = try await Self.withDeadline(deadline) { [session, request, data] in
            try await session.upload(for: request, from: data)
        }
        try Self.requireSuccessStatus(response, body: body)
        return try Self.decoder.decode(UploadResponse.self, from: body).storageId
    }

    /// Wall-clock deadline for one upload: at least 45 s, plus time for 32 KB/s (256 kbit/s)
    /// so a trickling connection cannot hang forever while a large video on slow mobile still finishes.
    static func uploadDeadline(forByteCount byteCount: Int) -> Duration {
        max(.seconds(45), .seconds(Int64(max(0, byteCount)) / 32_000 + 30))
    }

    private func call<Result: Decodable>(
        kind: String,
        path: String,
        args: some Encodable
    ) async throws -> Result {
        let start = ContinuousClock.now
        do {
            var request = URLRequest(url: deploymentURL.appending(path: "api/\(kind)"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let token = try await token(for: path) {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            request.httpBody = try Self.encoder.encode(
                RequestBody(path: path, args: args, format: "json")
            )

            let (body, response) = try await send(request, kind: kind, since: start)
            try Self.requireSuccessStatus(response, body: body)

            let envelope = try Self.decoder.decode(ResponseEnvelope<Result>.self, from: body)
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
                throw PaeoniaConvexError.server(
                    code: envelope.errorData?.code,
                    message: envelope.errorData?.message ?? envelope.errorMessage ?? "Unknown error"
                )
            }
        } catch {
            Self.logger.error("""
                \(kind, privacy: .public) \(path, privacy: .public) failed after \
                \(Self.milliseconds(since: start), privacy: .public) ms: \(error.logDescription, privacy: .public)
                """)
            if !error.isCancellation {
                Self.callObserver.withLock { $0 }?(.failed(kind: kind, path: path, error: error))
            }
            throw error
        }
    }

    /// Sends one HTTP call within its total budget. Read-only queries get one quick retry
    /// on a transient socket drop or stale-connection timeout so a brief tunnel hiccup
    /// recovers without waiting 20 seconds or surfacing a failure banner.
    private func send(
        _ baseRequest: URLRequest,
        kind: String,
        since start: ContinuousClock.Instant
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
                return try await Self.withDeadline(.seconds(attemptTimeout)) { [session, request] in
                    try await session.data(for: request)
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
    static func isRetryableTransientError(_ error: any Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .networkConnectionLost, .timedOut, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed:
            return true
        default:
            return false
        }
    }

    /// Logs a slow token so a call stuck before it reaches the network shows up.
    private func token(for path: String) async throws -> String? {
        let start = ContinuousClock.now
        let token = try await Self.withDeadline(.seconds(10), operation: tokenProvider)
        let milliseconds = Self.milliseconds(since: start)
        if milliseconds > 2_000 {
            Self.logger.notice("Token for \(path, privacy: .public) took \(milliseconds, privacy: .public) ms")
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
    /// they keep the 60-second system default. Uploads in `upload` keep it too,
    /// because a photo on a slow connection needs the time.
    static func timeoutInterval(forKind kind: String) -> TimeInterval {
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

    /// Formats a Date as UTC ISO-8601 with milliseconds (`YYYY-MM-DDTHH:MM:SS.sssZ`) without
    /// allocating `Date.ISO8601FormatStyle` or touching ICU on every timestamp.
    static func formatISO8601(_ date: Date) -> String {
        FastUTCISO8601.format(date)
    }

    /// Zero-allocation fast parser for UTC RFC3339 timestamps (`YYYY-MM-DDTHH:MM:SS(.f+)Z`),
    /// falling back to `Date.ISO8601FormatStyle` for non-UTC offsets or unusual formats.
    static func parseISO8601(_ string: String) -> Date? {
        FastUTCISO8601.parse(string)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatISO8601(date))
        }
        return encoder
    }()

    static let decoder: JSONDecoder = {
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
nonisolated enum PaeoniaConvexCallOutcome: Sendable {
    /// A mutation or action succeeded.
    case wrote(path: String)
    /// A query, mutation or action failed. A cancelled call is not a failure and is left out.
    case failed(kind: String, path: String, error: any Error)
}

/// Empty argument object for functions that take no arguments.
nonisolated struct PaeoniaConvexNoArgs: Encodable, Sendable {}

/// Result type for calls whose return value is not needed.
nonisolated struct PaeoniaConvexIgnoredResult: Decodable, Sendable {
    init(from decoder: Decoder) throws {}
}

nonisolated extension Error {
    /// Whether the error only means the work was cancelled, such as a superseded
    /// reload or a screen that went away. It is not a real failure, so callers
    /// swallow it instead of showing an error. Foundation reports a cancelled
    /// URLSession task as `URLError.cancelled` (-999) rather than Swift's
    /// `CancellationError`, so both count. See the `.task(id:)` note in docs/ios/architecture.md.
    var isCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }
}

nonisolated enum PaeoniaConvexError: Error, Equatable, CustomStringConvertible {
    case notAuthenticated
    /// A function threw. `code` is the SQLSTATE-style code the backend kept
    /// from the Supabase era, and `message` is the exact backend message.
    case server(code: String?, message: String)
    case http(status: Int, body: String)

    /// The SQLSTATE code the backend returns when the user has no access, such as a
    /// lapsed subscription, a missing sign-in or a rule about who may act.
    static let accessDeniedCode = "42501"
    /// The code the backend returns when this person sent too much at once. A rate
    /// limit gives the call back after a wait, so a write that gets it keeps retrying.
    static let tooManyRequestsCode = "53300"

    var description: String {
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
    /// so it can be logged as public. A server error without a code is a Convex
    /// system error such as a function timeout, so its message is safe to show.
    var logDescription: String {
        if isCancellation {
            return "cancelled"
        }
        if let error = self as? PaeoniaConvexError {
            switch error {
            case .notAuthenticated:
                return "notAuthenticated"
            case let .server(code?, _):
                return "server \(code)"
            case let .server(nil, message):
                return "server: \(message)"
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

private nonisolated enum FastUTCISO8601 {
    private static let fallbackFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let fallbackWhole = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    private struct CivilDate {
        let year: Int
        let month: Int
        let day: Int
    }

    static func format(_ date: Date) -> String {
        let totalMillis = Int64((date.timeIntervalSince1970 * 1_000).rounded())
        var millis = Int(totalMillis % 1_000)
        var totalSeconds = totalMillis / 1_000
        if millis < 0 {
            millis += 1_000
            totalSeconds -= 1
        }
        var daySeconds = Int(totalSeconds % 86_400)
        var days = totalSeconds / 86_400
        if daySeconds < 0 {
            daySeconds += 86_400
            days -= 1
        }
        let civil = civilFromDays(days)
        guard civil.year >= 0, civil.year <= 9_999 else {
            return Date(timeIntervalSince1970: (Double(totalMillis) + 0.5) / 1_000)
                .formatted(fallbackFractional)
        }
        return encode(civil: civil, daySeconds: daySeconds, millis: millis)
    }

    static func parse(_ string: String) -> Date? {
        if let fast = parseFastUTC(string) {
            return fast
        }
        if let date = try? Date(string, strategy: fallbackFractional) {
            return date
        }
        return try? Date(string, strategy: fallbackWhole)
    }

    /// Howard Hinnant's civil-from-days algorithm (exact proleptic Gregorian calendar).
    private static func civilFromDays(_ days: Int64) -> CivilDate {
        let shifted = days + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let doe = Int(shifted - era * 146_097)
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
        let baseYear = yoe + Int(era) * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        return CivilDate(year: baseYear + (month <= 2 ? 1 : 0), month: month, day: day)
    }

    /// Howard Hinnant's days-from-civil algorithm.
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int64 {
        let adjYear = year - (month <= 2 ? 1 : 0)
        let era = (adjYear >= 0 ? adjYear : adjYear - 399) / 400
        let yoe = adjYear - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return Int64(era) * 146_097 + Int64(doe) - 719_468
    }

    private static func encode(civil: CivilDate, daySeconds: Int, millis: Int) -> String {
        let hour = daySeconds / 3_600
        let minute = (daySeconds % 3_600) / 60
        let second = daySeconds % 60
        var bytes = [UInt8](repeating: 0, count: 24)
        @inline(__always) func digit(_ val: Int) -> UInt8 { UInt8(48 + val) }
        bytes[0] = digit(civil.year / 1_000)
        bytes[1] = digit((civil.year / 100) % 10)
        bytes[2] = digit((civil.year / 10) % 10)
        bytes[3] = digit(civil.year % 10)
        bytes[4] = 45
        bytes[5] = digit(civil.month / 10)
        bytes[6] = digit(civil.month % 10)
        bytes[7] = 45
        bytes[8] = digit(civil.day / 10)
        bytes[9] = digit(civil.day % 10)
        bytes[10] = 84
        bytes[11] = digit(hour / 10)
        bytes[12] = digit(hour % 10)
        bytes[13] = 58
        bytes[14] = digit(minute / 10)
        bytes[15] = digit(minute % 10)
        bytes[16] = 58
        bytes[17] = digit(second / 10)
        bytes[18] = digit(second % 10)
        bytes[19] = 46
        bytes[20] = digit(millis / 100)
        bytes[21] = digit((millis / 10) % 10)
        bytes[22] = digit(millis % 10)
        bytes[23] = 90
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    private static func parseFastUTC(_ string: String) -> Date? {
        let count = string.utf8.count
        guard count >= 20, count <= 32 else { return nil }
        guard let parsed = string.utf8.withContiguousStorageIfAvailable({ bytes in
            parseBytes(bytes, count: count)
        }) else {
            return nil
        }
        return parsed
    }

    private static func parseBytes(_ bytes: UnsafeBufferPointer<UInt8>, count: Int) -> Date? {
        guard bytes[4] == 45, bytes[7] == 45,
              bytes[10] == 84 || bytes[10] == 116,
              bytes[13] == 58, bytes[16] == 58,
              bytes[count - 1] == 90 || bytes[count - 1] == 122
        else { return nil }
        guard let year = parseDigits(bytes, start: 0, length: 4),
              let month = parseDigits(bytes, start: 5, length: 2),
              let day = parseDigits(bytes, start: 8, length: 2),
              let hour = parseDigits(bytes, start: 11, length: 2),
              let minute = parseDigits(bytes, start: 14, length: 2),
              let second = parseDigits(bytes, start: 17, length: 2),
              isValidDateTime(CivilDate(year: year, month: month, day: day), hour: hour, minute: minute, second: second),
              let fracSeconds = parseFractionalSeconds(bytes, count: count)
        else { return nil }
        let days = daysFromCivil(year: year, month: month, day: day)
        let wholeSeconds = days * 86_400 + Int64(hour * 3_600 + minute * 60 + second)
        return Date(timeIntervalSince1970: Double(wholeSeconds) + fracSeconds)
    }

    @inline(__always)
    private static func parseDigits(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, length: Int) -> Int? {
        var result = 0
        for offset in 0..<length {
            let byte = bytes[start + offset]
            guard byte >= 48, byte <= 57 else { return nil }
            result = result * 10 + Int(byte - 48)
        }
        return result
    }

    private static func parseFractionalSeconds(_ bytes: UnsafeBufferPointer<UInt8>, count: Int) -> Double? {
        guard count > 20 else { return 0.0 }
        guard bytes[19] == 46, count > 21 else { return nil }
        var frac = 0.0
        var scale = 0.1
        for idx in 20..<(count - 1) {
            let byte = bytes[idx]
            guard byte >= 48, byte <= 57 else { return nil }
            frac += Double(byte - 48) * scale
            scale *= 0.1
        }
        return frac
    }

    private static func isValidDateTime(_ civil: CivilDate, hour: Int, minute: Int, second: Int) -> Bool {
        guard civil.month >= 1, civil.month <= 12, civil.day >= 1, hour <= 23, minute <= 59, second <= 59 else {
            return false
        }
        let maxDay: Int
        switch civil.month {
        case 2:
            let year = civil.year
            maxDay = ((year % 4 == 0 && year % 100 != 0) || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11:
            maxDay = 30
        default:
            maxDay = 31
        }
        return civil.day <= maxDay
    }
}
