import AVFoundation
import Foundation
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import PaeoniaApp

/// What arrives of a film, a memory, a link beside a picture and a picture without a file, and what goes before the
/// queue.
extension ShareMenuTests {
    /// The camera and the Photos editor stop a film a moment after the limit, and the last packet of sound ends later
    /// still. The partner's phone measures the file itself, and shows nothing that is longer than the limit.
    @Test(arguments: [
        (60.0, .story, 60_000), (60.3, .story, 60_000), (180.0, .justUs, 180_000), (180.3, .justUs, 180_000),
    ] as [(Double, SharedParcel.Place, Int)])
    func aVideoAtTheLimitCanBePlayedByThePartner(seconds: Double, place: SharedParcel.Place, limit: Int) async throws {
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
        try await EncryptedMediaPlayback.validateVideo(
            at: file,
            metadata: EncryptedMediaMetadata(
                mimeType: "video/mp4", fileExtension: "mp4", width: 160, height: 120, durationMs: limit),
            for: MediaFileIdentity(
                id: UUID(), ownerUserID: account.userID, parentID: UUID(), reserveOperationID: UUID(),
                purpose: place == .story ? "story_photo" : "thread_message", mediaType: "video"))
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

    /// Many apps share a picture they have in memory. What iOS makes of it is not a picture file, but has one in it.
    /// Opening a large picture takes more memory than the share menu has, so the file is taken out as it is.
    @Test func aPictureWithoutAFileCanBeRead() async throws {
        let picture = try #require(UIImage(data: ShareMenuPhone.photo(2)))
        let provider = NSItemProvider(item: picture, typeIdentifier: UTType.image.identifier)
        typealias Handed = (isPicture: Bool, unarchived: Data?, isUnopened: Bool)
        let handed: Handed = try await withCheckedThrowingContinuation { done in
            _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { file, error in
                done.resume(with: Result {
                    guard let file else { throw error ?? CocoaError(.fileReadUnknown) }
                    let unarchived = try HandedPicture.unarchived(file)
                    let isUnopened = try unarchived.map { try Data(contentsOf: file).firstRange(of: $0) != nil }
                    return (UIImage(contentsOfFile: file.path) != nil, unarchived, isUnopened == true)
                })
            }
        }
        #expect(!handed.isPicture)
        #expect(handed.isUnopened)
        #expect(ShareMenuPhone.number(of: handed.unarchived) == 2)

        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try ShareMenuPhone.photo(2).write(to: file)
        #expect(try HandedPicture.unarchived(file) == nil)
        try Data("not a picture".utf8).write(to: file)
        #expect(throws: (any Error).self) { try HandedPicture.unarchived(file) }
    }

    /// The app closed right after it had queued a parcel. That must be known before the queue sends its writes and
    /// forgets them. New parcels wait, so opening their photos doesn't hold up what the person writes now.
    @Test func onlyWhatIsQueuedAlreadyGoesBeforeTheQueue() async throws {
        let phone = try ShareMenuPhone(account: account)
        defer { phone.erase() }
        try await phone.share(photos: 1, to: [.justUs, .memories])
        let copy = try phone.copyWaiting()
        #expect(await phone.takeIn())
        let queued = try await phone.queued().map(\.operation.id)
        try phone.putBack(copy)
        phone.forgetTaken()
        try await phone.share(photos: 1, to: [.story])
        #expect(phone.waiting.count == 2)

        await phone.inbox.clearQueued(for: account)
        #expect(phone.waiting.count == 1)
        #expect(try await phone.queued().map(\.operation.id) == queued)
        #expect(await phone.takeIn())
        #expect(try await phone.queued().count == queued.count + 1)
    }
}
