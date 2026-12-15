import Foundation

nonisolated private struct MediaSignedURLRequest: Encodable, Sendable {
    let mediaAssetID: UUID
    let expiresInSeconds: Int

    enum CodingKeys: String, CodingKey {
        case mediaAssetID = "p_media_asset_id"
        case expiresInSeconds = "p_expires_in_seconds"
    }
}

/// A row of `media:get_media_signed_url`. `signed_url` is a plain GET URL that
/// needs no auth header.
nonisolated struct MediaSignedURLRow: Decodable, Sendable {
    let signedURL: URL

    enum CodingKeys: String, CodingKey {
        case signedURL = "signed_url"
    }
}

extension PaeoniaConvexClient {
    /// Returns a download URL for a media asset, or nil when the backend returns no row.
    nonisolated func signedMediaURL(for mediaAssetID: UUID, expiresInSeconds: Int) async throws -> URL? {
        let rows: [MediaSignedURLRow] = try await mutation(
            "media:get_media_signed_url",
            args: MediaSignedURLRequest(
                mediaAssetID: mediaAssetID,
                expiresInSeconds: expiresInSeconds
            )
        )
        return rows.first?.signedURL
    }
}

/// Remembers media assets that just failed for a reason retrying will not fix, such as
/// a missing or forbidden file or a response that is not an image. While an asset is
/// remembered, showing it again skips the signed URL request and the download. It
/// forgets the asset after `retryAfter` seconds, and a connection error is never
/// recorded, because that may pass.
nonisolated struct MediaMissLog: Sendable {
    let retryAfter: TimeInterval
    private var missedAt: [UUID: Date] = [:]

    init(retryAfter: TimeInterval = 60) {
        self.retryAfter = retryAfter
    }

    func isRecentMiss(_ mediaAssetID: UUID, now: Date = Date()) -> Bool {
        guard let missedAt = missedAt[mediaAssetID] else { return false }
        return now.timeIntervalSince(missedAt) < retryAfter
    }

    mutating func record(_ mediaAssetID: UUID, now: Date = Date()) {
        missedAt[mediaAssetID] = now
    }

    mutating func removeAll() {
        missedAt.removeAll()
    }

    /// Whether a failed signed URL request is worth remembering. A lost connection, a timeout,
    /// a transient 5xx/408/429 gateway error, a cancelled request and a refusal for too many
    /// requests are likely to work on a later try.
    static func isLasting(_ error: any Error) -> Bool {
        if error is URLError || error.isCancellation || MediaLinkPacing.isTooManyRequests(error) {
            return false
        }
        if case let PaeoniaConvexError.http(status, _) = error,
           status >= 500 || status == 408 || status == 429 {
            return false
        }
        if case PaeoniaConvexError.server(code: nil, _) = error {
            return false
        }
        return true
    }

    /// Whether an HTTP status means the file is not there or not allowed.
    static func isLasting(statusCode: Int) -> Bool {
        (400..<500).contains(statusCode) && statusCode != 408 && statusCode != 429
    }
}

/// Holds back the photo services' signed link requests after the server refuses one with `53300`,
/// because this account asked for too many. The limit is the account's, so one refusal makes every
/// photo wait. The server's `mediaLink` bucket gives 30 links a minute back, so the wait starts at
/// `baseDelay` and doubles while refusals continue, up to `maximumDelay`, times a random 1 to 1.5 so
/// phones refused together do not ask again together. A grid asks for many links at once and the
/// server refuses them together, so the refusals of requests that started before a wait began do
/// not make it longer. A link that works ends the wait, also for the requests that sleep in it. A
/// refused request is asked once more after the wait.
actor MediaLinkPacing {
    static let shared = MediaLinkPacing()

    private let baseDelay: TimeInterval
    private let maximumDelay: TimeInterval
    private var refusalsInARow = 0
    /// How many waits have begun. A request notes it when it starts.
    private var waitsBegun = 0
    private var resumeAt: Date?

    init(baseDelay: TimeInterval = 10, maximumDelay: TimeInterval = 120) {
        self.baseDelay = baseDelay
        self.maximumDelay = maximumDelay
    }

    nonisolated static func isTooManyRequests(_ error: any Error) -> Bool {
        guard case let .server(code, _)? = error as? PaeoniaConvexError else { return false }
        return code == PaeoniaConvexError.tooManyRequestsCode
    }

    /// Runs `request` once any wait is over. Throws the second refusal, so a photo on screen
    /// asks at most twice and shows again blank instead of asking in a loop.
    func run<Result: Sendable>(_ request: @Sendable () async throws -> Result) async throws -> Result {
        var refused = false
        while true {
            try await waitWhilePaused()
            let wave = waitsBegun
            do {
                let result = try await request()
                refusalsInARow = 0
                resumeAt = nil
                return result
            } catch where Self.isTooManyRequests(error) {
                if wave == waitsBegun { beginWait() }
                if refused { throw error }
                refused = true
            }
        }
    }

    /// Sleeps until the wait is over, looking again each second, because a link that works ends it.
    private func waitWhilePaused() async throws {
        while let resumeAt, resumeAt > Date() {
            try await Task.sleep(for: .seconds(min(1, resumeAt.timeIntervalSinceNow)))
        }
    }

    private func beginWait() {
        refusalsInARow += 1
        waitsBegun += 1
        let delay = min(baseDelay * pow(2, Double(min(refusalsInARow - 1, 10))), maximumDelay)
        resumeAt = Date().addingTimeInterval(delay * .random(in: 1...1.5))
    }
}

nonisolated enum MediaDownloadCheck {
    /// Whether a download is a web page, such as the sign-in page of a captive portal
    /// that answers 200 for any address. Daily answers carry photos and voice notes,
    /// so this catches a page without needing to know which of the two was asked for.
    static func isWebPage(_ data: Data, mimeType: String?) -> Bool {
        if let mimeType, mimeType.lowercased().hasPrefix("text/") {
            return true
        }
        let first = data.first { !$0.isASCIIWhitespace }
        return first == UInt8(ascii: "<")
    }
}

private extension UInt8 {
    nonisolated var isASCIIWhitespace: Bool {
        self == 0x20 || (0x09...0x0D).contains(self)
    }
}
