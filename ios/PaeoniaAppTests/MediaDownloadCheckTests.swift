import Foundation
import Testing
@testable import PaeoniaApp

struct MediaDownloadCheckTests {
    @Test func aSignInPageIsNotMedia() {
        let page = Data("  <!doctype html><html></html>".utf8)

        #expect(MediaDownloadCheck.isWebPage(page, mimeType: nil))
        #expect(MediaDownloadCheck.isWebPage(Data([1, 2, 3]), mimeType: "text/html"))
        #expect(!MediaDownloadCheck.isWebPage(Data([0xFF, 0xD8, 0xFF]), mimeType: "image/jpeg"))
        #expect(!MediaDownloadCheck.isWebPage(Data([0, 0, 0, 0x20]), mimeType: "audio/mp4"))
    }

    @Test func aMissIsRememberedOnlyForTheRetryWindow() {
        var log = MediaMissLog(retryAfter: 60)
        let assetID = UUID()
        let start = Date(timeIntervalSince1970: 1_000)

        #expect(!log.isRecentMiss(assetID, now: start))
        log.record(assetID, now: start)
        #expect(log.isRecentMiss(assetID, now: start.addingTimeInterval(59)))
        #expect(!log.isRecentMiss(assetID, now: start.addingTimeInterval(60)))

        log.record(assetID, now: start)
        log.removeAll()
        #expect(!log.isRecentMiss(assetID, now: start))
    }

    @Test func onlyLastingFailuresAreRemembered() {
        #expect(MediaMissLog.isLasting(statusCode: 403))
        #expect(MediaMissLog.isLasting(statusCode: 404))
        #expect(!MediaMissLog.isLasting(statusCode: 408))
        #expect(!MediaMissLog.isLasting(statusCode: 429))
        #expect(!MediaMissLog.isLasting(statusCode: 500))
        #expect(!MediaMissLog.isLasting(URLError(.notConnectedToInternet)))
        #expect(MediaMissLog.isLasting(DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: ""))))
        let denied = PaeoniaConvexError.server(code: PaeoniaConvexError.accessDeniedCode, message: "")
        #expect(MediaMissLog.isLasting(denied))
        #expect(!MediaMissLog.isLasting(Self.refusal))
        #expect(!MediaMissLog.isLasting(CancellationError()))
        // Right after pairing, the partner's phone wraps their photo for the couple within seconds.
        #expect(!MediaMissLog.isLasting(PaeoniaConvexError.mediaNotSharedYet))
    }

    private static let refusal = PaeoniaConvexError.server(
        code: PaeoniaConvexError.tooManyRequestsCode,
        message: "too many requests: mediaLink"
    )

    private static func pacing() -> MediaLinkPacing {
        MediaLinkPacing(baseDelay: 0.05, maximumDelay: 0.05)
    }

    @Test func aRefusedLinkIsAskedOnceMoreAfterTheWait() async throws {
        let pacing = Self.pacing()
        let asked = LockedBox<[Date]>([])
        let result = try await pacing.run {
            asked.mutate { $0.append(Date()) }
            if asked.value.count == 1 { throw Self.refusal }
            return 7
        }
        #expect(result == 7)
        #expect(asked.value.count == 2)
        #expect(asked.value[1].timeIntervalSince(asked.value[0]) >= 0.05)
    }

    /// A second refusal reaches the photo, which shows blank, and the next photo waits too.
    @Test func aSecondRefusalIsThrownAndTheNextLinkWaits() async throws {
        let pacing = Self.pacing()
        let asked = LockedBox<[Date]>([])
        await #expect(throws: PaeoniaConvexError.self) {
            try await pacing.run { () async throws -> Int in
                asked.mutate { $0.append(Date()) }
                throw Self.refusal
            }
        }
        #expect(asked.value.count == 2)

        _ = try await pacing.run { asked.mutate { $0.append(Date()) } }
        #expect(asked.value.count == 3)
        #expect(asked.value[2].timeIntervalSince(asked.value[1]) >= 0.05)
    }

    /// A grid asks for five links at once and the server refuses all five. That is one refusal, so
    /// the wait does not double four times over.
    @Test func refusalsOfOneWaveCountOnce() async throws {
        let pacing = MediaLinkPacing(baseDelay: 0.2, maximumDelay: 10)
        let asked = LockedBox<[Int: Int]>([:])
        let start = Date()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for photo in 0..<5 {
                group.addTask {
                    _ = try await pacing.run {
                        asked.mutate { $0[photo, default: 0] += 1 }
                        try await Task.sleep(for: .milliseconds(50))
                        if asked.value[photo] == 1 { throw Self.refusal }
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(asked.value.values.allSatisfy { $0 == 2 })
        #expect(Date().timeIntervalSince(start) < 1.5)
    }

    /// A link that works while others sleep in a wait ends the wait for them too.
    @Test func aLinkThatWorksWakesTheRequestsThatWait() async throws {
        let pacing = MediaLinkPacing(baseDelay: 10, maximumDelay: 10)
        let refusedOnce = LockedBox(false)
        let start = Date()
        async let slow: Void = pacing.run { try await Task.sleep(for: .milliseconds(300)) }
        try await Task.sleep(for: .milliseconds(50))
        try await pacing.run {
            if !refusedOnce.value {
                refusedOnce.mutate { $0 = true }
                throw Self.refusal
            }
        }
        try await slow
        #expect(Date().timeIntervalSince(start) < 3)
    }
}
