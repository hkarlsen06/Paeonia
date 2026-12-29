import CryptoKit
import Foundation

extension CameraSender {
    /// "Just us" from the share menu is an ordinary message that stays. What people share from Photos and Safari
    /// is often something to come back to. The camera's own "Just us" is view once.
    nonisolated static let sharesViewOnce = false

    /// Queues everything in the parcel in one save, or nothing. `token` is from before the parcel was opened.
    func send(
        _ opened: OpenedParcel, from account: Account, token: LocalPrivacyWriteGuard.Token
    ) async throws -> Saved {
        let shared = opened.parcel
        // A memory without a date of its own gets the day the person shared it, also when it had to wait.
        let now = shared.sharedAt
        let pictures = opened.media.map {
            Picture(media: $0, words: "", accessibilityText: "", account: account, token: token)
        }
        var parcel = Parcel()
        parcel.saved.videoGeneration = await VideoFileCache.shared?.privacyGeneration ?? 0
        do {
            for place in shared.places {
                switch place {
                case .justUs:
                    try await pack(
                        shared.text, pictures, to: .couple, viewOnce: Self.sharesViewOnce, from: account, token: token,
                        into: &parcel)
                case let .question(id):
                    try await pack(
                        shared.text, pictures, to: .question(id), viewOnce: false, from: account, token: token,
                        into: &parcel)
                case .story:
                    for picture in pictures { try await packStory(picture, into: &parcel) }
                case .memories:
                    let today = MemoryTimeline.localDateString(for: now)
                    let day = PhotoDay.defaultDay(of: await PhotoDay.days(in: opened.photos), today: today) ?? today
                    let title = title(of: shared, day: day, now: now)
                    try await packMemory(pictures, title: title, day: day, into: &parcel)
                }
            }
            guard !parcel.requests.isEmpty else { throw Failure.unreadable }
            for index in parcel.requests.indices {
                parcel.requests[index].waitedForSubscription = opened.waitedForSubscription
            }
            try await save(parcel, from: account, token: token)
        } catch {
            parcel.deleteFiles()
            throw error
        }
        return parcel.saved
    }

    private func pack(
        _ text: String?, _ pictures: [Picture], to subject: ThreadChatSubject, viewOnce: Bool, from account: Account,
        token: LocalPrivacyWriteGuard.Token, into parcel: inout Parcel
    ) async throws {
        if let text {
            try await packMessage(text, nil, to: subject, viewOnce: false, from: account, token: token, into: &parcel)
        }
        if viewOnce {
            for picture in pictures { try await packMessage(picture, to: subject, viewOnce: true, into: &parcel) }
            return
        }
        let size = ThreadChatAttachmentStaging.maximumAttachments
        for start in stride(from: 0, to: pictures.count, by: size) {
            var attachments: [ThreadChatAttachment] = []
            for index in start..<min(start + size, pictures.count) {
                let attachment: ThreadChatAttachment
                if let small = parcel.smallPhotos[index] {
                    attachment = small
                } else {
                    attachment = try await ThreadChatAttachment.fromShareMenu(pictures[index].media)
                }
                // A GIF or a video has a file, and each message needs its own.
                if attachment.localBytes != nil { parcel.smallPhotos[index] = attachment }
                attachments.append(attachment)
                parcel.attachments.append(attachment)
            }
            guard let payload = ThreadChatAttachmentsPayload(sending: attachments, operations: operationProvider)
            else { throw Failure.unreadable }
            try await packMessage(
                "", payload, to: subject, viewOnce: false, from: account, token: token, into: &parcel)
        }
    }

    private func title(of shared: SharedParcel, day: String, now: Date) -> String {
        var choice = CameraSendChoice()
        choice.memoryTitle = MemoryDataService.prefix(
            shared.memoryTitle, fittingCodePoints: MemoryDataService.titleCharacterLimit)
        return choice.savedMemoryTitle(on: MemoryTimeline.pickerDate(forLocalDate: day) ?? now)
    }
}

private extension OpenedParcel {
    var photos: [Data] {
        media.compactMap { if case let .photo(data) = $0 { data } else { nil } }
    }
}

private extension ThreadChatAttachment {
    /// As a pick in the chat, so an animated GIF still moves.
    static func fromShareMenu(_ media: StoryPostMedia) async throws -> ThreadChatAttachment {
        if case let .photo(data) = media {
            do {
                return try await ThreadChatAttachmentStaging.compressKeepingAnimation(data)
            } catch ImageCompressor.CompressionError.animatedGIFTooBig {
                // The share menu refuses one that is too big, so this is a last resort. It goes as a still picture.
            }
        }
        guard let attachment = await fromCamera(media, words: "", accessibilityText: "") else {
            throw CameraSender.Failure.unreadable
        }
        return attachment
    }
}

/// Gives the writes of one parcel ids that come from the parcel's own. When the app closes right after it has queued
/// a parcel, it finds them in the outbox and doesn't queue it again. The server can't stand in for that: the ids of
/// messages, stories, memories and files are new each time, so it refuses a second write but doesn't know it as the
/// first one, and the person would see it as not sent.
final class ShareMenuOperations: SyncClientOperationProviding {
    private let parcel: UUID
    private let madeAt: Date?
    private let base: any SyncClientOperationProviding
    private var count = 0

    /// `madeAt` is when the person shared it, for a parcel whose day may have passed (`hasMissedItsDay`).
    init(parcel: UUID, madeAt: Date?, base: any SyncClientOperationProviding) {
        self.parcel = parcel
        self.madeAt = madeAt
        self.base = base
    }

    func makeOperation() -> SyncClientOperation {
        let next = base.makeOperation()
        defer { count += 1 }
        return SyncClientOperation(
            id: Self.id(count, of: parcel), clientID: next.clientID, clientSequence: next.clientSequence,
            localCreatedAt: madeAt ?? next.localCreatedAt)
    }

    static func id(_ index: Int, of parcel: UUID) -> UUID {
        let digest = SHA256.hash(data: Data("paeonia.share.operation.v1/\(parcel.uuidString)/\(index)".utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}
