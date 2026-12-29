import AVFoundation
import Foundation
import Testing
@testable import PaeoniaApp

/// What arrives of a film, a memory and a link beside a picture.
extension ShareMenuTests {
    /// The camera and the Photos editor stop a film a moment after the limit, and the last packet of sound ends later
    /// still. The server's own limit is exact, so a film that says a millisecond more is never sent.
    @Test(arguments: [
        (60.0, .story, 60_000), (60.3, .story, 60_000), (180.0, .justUs, 180_000), (180.3, .justUs, 180_000),
    ] as [(Double, SharedParcel.Place, Int)])
    func aVideoAtTheLimitIsCutToIt(seconds: Double, place: SharedParcel.Place, limit: Int) async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.shareVideo(seconds: seconds, to: [place])
        #expect(await phone.takeIn())
        let video = place == .story
            ? try #require(try await phone.uploads(of: .postStory).first.map { ($0.durationMs, $0.videoFileURL) })
            : try #require(try await phone.messages().first?.message.attachments?.first
                .map { ($0.durationMs, $0.localFileURL) })
        #expect(video.0 == limit)
        let file = try #require(video.1)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(abs(try await AVURLAsset(url: file).load(.duration).seconds * 1_000 - Double(limit)) < 100)
    }

    /// It may wait past midnight, or for weeks when the subscription lapses.
    @Test func aMemoryGetsTheDayItWasShared() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        let shared = Date.now.addingTimeInterval(-3 * 86_400)
        try await phone.share(photos: 1, to: [.memories], at: shared)
        #expect(await phone.takeIn())
        let memories = try await phone.memories.load(ownerUserID: account.userID)
        #expect(memories.map(\.snapshot.memoryDate) == [MemoryTimeline.localDateString(for: shared)])
    }

    @Test func aLinkBesideAPictureGoesToTheChatsBeforeIt() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(photos: 1, with: "https://example.org/a", to: [.justUs, .story])
        #expect(await phone.takeIn())
        let messages = try await phone.messages().map(\.message)
        #expect(messages.map(\.body) == ["https://example.org/a", ""])
        #expect(messages.map { $0.attachments?.count ?? 0 } == [0, 1])
        #expect(try await phone.uploads(of: .postStory).count == 1)
    }
}
