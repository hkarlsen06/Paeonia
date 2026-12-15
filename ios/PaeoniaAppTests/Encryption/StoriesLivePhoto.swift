#if DEBUG && targetEnvironment(simulator)
import CryptoKit
import Foundation
import Synchronization
@testable import PaeoniaApp

/// Only the simulator proof uses these synthetic markers and isolated caches.
/// Fail with a stage name so a failed check never prints the frame or the signed URL.
final class StoriesLivePhoto: Sendable {
    enum Failure: Error {
        case upload, post, plaintext, wire, binding, persistence, download, locked
    }

    let id = UUID()
    private let asset = UUID()
    private let caption: String
    private let description = UUID().encryptionID
    private let author: EncryptionIdentity
    private let jpeg: Data
    private let metadata = EncryptedMediaTests.jpeg
    private let reserve: SyncClientOperation
    private let finalize: SyncClientOperation
    private let post: SyncClientOperation
    private let reference = Mutex<EncryptedMediaReference?>(nil)
    private let downloads = Mutex(0)

    init(author: EncryptionIdentity, caption: String = UUID().encryptionID) throws {
        self.caption = caption
        self.author = author
        jpeg = try EncryptedMediaTests.photo()
        let client = UUID()
        reserve = SyncClientOperation(clientID: client, clientSequence: 1)
        finalize = SyncClientOperation(clientID: client, clientSequence: 2)
        post = SyncClientOperation(clientID: client, clientSequence: 3)
    }

    func send(using gateway: LiveStoriesGateway, at directory: URL) async throws {
        let store = EncryptedMediaUploadStore(directory: directory)
        let upload = MediaUpload(
            parentKind: "story", parentID: id, purpose: "story_photo", mediaType: "image",
            mimeType: metadata.mimeType, fileExtension: metadata.fileExtension, coupleID: author.coupleID,
            accessibilityText: description, width: metadata.width, height: metadata.height, mediaAssetID: asset
        )
        let uploaded = try await MediaUploader(client: gateway.client, store: store).upload(
            jpeg, as: upload, reserveOperation: reserve, finalizeOperation: finalize
        )
        guard uploaded == asset else { throw Failure.upload }
        try await store.removeAll()
        guard let story = try await gateway.post(id: id, mediaAssetID: uploaded, caption: caption, operation: post),
              matches(story) else { throw Failure.post }
    }

    func checkForPlaintext(_ data: Data) throws {
        let markers = [caption, description, jpeg.base64EncodedString(), SHA256.hash(data: jpeg).paeoniaHexString]
        guard !data.contains(jpeg), !markers.contains(where: { data.contains(Data($0.utf8)) }) else {
            throw Failure.plaintext
        }
    }

    /// Check the native frame before LiveQueryService opens it. The service verifies
    /// the signatures and must recover the original dimensions from the descriptor.
    func checkWire(_ row: [String: Any]) throws {
        guard row["author_user_id"] as? String == author.userID.encryptionID,
              row["media_asset_id"] as? String == asset.encryptionID,
              row["caption_revision"] as? String == post.id.encryptionID,
              row["width"] is NSNull, row["height"] is NSNull, row["duration_ms"] is NSNull,
              row["mime_type"] as? String == EncryptedMedia.mimeType,
              let media = row["encrypted_media"] as? [String: Any] else { throw Failure.wire }
        let signed = try JSONDecoder().decode(
            EncryptedMediaReference.self, from: JSONSerialization.data(withJSONObject: media)
        )
        let item = MediaFileIdentity(
            id: asset, ownerUserID: author.userID, parentID: id, reserveOperationID: reserve.id,
            purpose: "story_photo", mediaType: "image"
        )
        guard signed.item == item else { throw Failure.binding }
        try check(row["caption"], .init("story_caption", object: id.encryptionID, revision: post.id.encryptionID))
        try check(row["accessibility_text"], .init(
            "media_description", object: id.encryptionID, revision: reserve.id.encryptionID, audience: .gated
        ))
        try check(signed.encryptedDescriptor, signed.binding(audience: .shared))
        reference.withLock { $0 = signed }
    }

    private func check(_ value: Any?, _ binding: ContentBinding) throws {
        guard let sealed = value as? String else { throw Failure.wire }
        let header = try ContentCipher.inspect(sealed)
        guard header.binding == binding, header.author == author.userID, header.device == author.deviceID,
              header.couple == author.coupleID, header.epoch == author.epochID, !header.imported else {
            throw Failure.binding
        }
    }

    func matches(_ page: StoriesSnapshot) -> Bool {
        page.cursor?.storyID == id && page.stories.contains(where: matches)
    }

    private func matches(_ story: Story) -> Bool {
        story.id == id && story.authorUserID == author.userID && story.mediaAssetID == asset &&
            story.caption == caption && story.accessibilityText == description && story.unreadable != true &&
            story.mediaType == .image && story.width == metadata.width && story.height == metadata.height &&
            story.durationMs == nil && !story.isSending
    }

    func checkDownload(
        _ page: StoriesSnapshot, recipient: PaeoniaConvexClient, at directory: URL
    ) async throws -> MemoryMediaImageService {
        guard matches(page), let story = page.stories.first(where: matches),
              let signed = reference.withLock({ $0 }) else { throw Failure.persistence }
        let images = MemoryMediaImageService(client: recipient, directoryURL: directory) { [self] request in
            let count = downloads.withLock {
                $0 += 1
                return $0
            }
            guard count == 1, let url = request.url, url.scheme == "http", let host = url.host(),
                  ["127.0.0.1", "localhost"].contains(host), url.path() == "/media" else {
                throw Failure.download
            }
            let (file, response) = try await EncryptedMediaDownload.network(request)
            do {
                let bytes = try Data(contentsOf: file)
                try checkForPlaintext(bytes)
                guard bytes.count == signed.byteSize,
                      SHA256.hash(data: bytes).paeoniaHexString == signed.sha256 else { throw Failure.download }
            } catch {
                try? FileManager.default.removeItem(at: file)
                throw error
            }
            return (file, response)
        }
        for _ in 0..<2 {
            guard await images.imageData(for: story.mediaAssetID, context: story.mediaContext) == jpeg,
                  downloads.withLock({ $0 }) == 1 else { throw Failure.download }
        }
        return images
    }

    func checkLocked(_ images: MemoryMediaImageService) async throws {
        let context = MediaReadContext(.story, parentID: id, authorID: author.userID)
        guard await images.imageData(for: asset, context: context) == nil,
              downloads.withLock({ $0 }) == 1 else { throw Failure.locked }
    }
}
#endif
