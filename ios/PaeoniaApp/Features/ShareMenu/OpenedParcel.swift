import CryptoKit
import Foundation
import ImageIO

/// A parcel from the share menu, opened, with its photos and videos ready to send in their order.
nonisolated struct OpenedParcel: Sendable {
    /// Nothing in it can ever be read, so there is nothing to wait for.
    struct Unreadable: Error {}

    let parcel: SharedParcel
    let media: [StoryPostMedia]
    let waitedForSubscription: Bool
    /// False when a photo or a video could never be read and was left out.
    var isWhole: Bool { media.count == parcel.items.count }
    /// Holds what is opened until the send has its own copies.
    private let folder: URL

    func deleteFiles() { try? FileManager.default.removeItem(at: folder) }

    @concurrent
    static func open(_ ready: ShareFolder.Ready, with key: P256.KeyAgreement.PrivateKey) async throws -> OpenedParcel {
        var context = ShareSeal.Context(door: ready.door, parcel: ready.parcel, name: ShareFolder.manifest)
        let manifest = ready.folder.appending(path: ShareFolder.manifest)
        let parcel: SharedParcel
        do {
            parcel = try JSONDecoder().decode(
                SharedParcel.self, from: ShareSeal.open(manifest, with: key, in: context))
            context.manifest = try Data(contentsOf: manifest)
        } catch where canNeverBeRead(error) {
            // It says where the rest goes.
            throw Unreadable()
        }

        // The launch sweep and the privacy purge clear this folder too.
        let folder = VideoPreparation.workingDirectoryURL().appending(path: "Share-\(ready.parcel.uuidString)")
        try? FileManager.default.removeItem(at: folder)
        var media: [StoryPostMedia] = []
        do {
            for (index, item) in parcel.items.enumerated() {
                try Task.checkCancellation()
                context.name = "\(index)"
                let file = ready.folder.appending(path: context.name)
                let opened = folder.appending(path: item == .video ? "\(index).mp4" : "\(index)")
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try ShareSeal.open(file, to: opened, with: key, in: context)
                    media.append(try await read(item, from: opened, limit: parcel.videoLimit))
                } catch where canNeverBeRead(error) {
                    // The others still go. Each file is sealed for its own place, so they are what was shared.
                    continue
                }
            }
            guard parcel.text != nil || !media.isEmpty else { throw Unreadable() }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return OpenedParcel(
            parcel: parcel, media: media, waitedForSubscription: ready.waitedForSubscription, folder: folder)
    }

    private static func read(
        _ item: SharedParcel.Item, from opened: URL, limit: SharedParcel.VideoLimit
    ) async throws -> StoryPostMedia {
        switch item {
        case .photo:
            // Twenty big originals would fill the memory, so they are read from the file when they are needed.
            let photo = try Data(contentsOf: opened, options: .alwaysMapped)
            guard isPicture(photo) else { throw ShareSeal.Failure.malformed }
            return .photo(photo)
        case .video:
            defer { try? FileManager.default.removeItem(at: opened) }
            return .video(try await VideoTranscoder.joiningPieces(
                opened, into: opened.deletingLastPathComponent(), maxDurationMs: limit.rawValue))
        }
    }

    /// The share menu has already shown the whole picture small, so this only looks at what kind of file it is.
    private static func isPicture(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil
    }

    /// It was changed or cut after the share menu sealed it, it is gone, or iOS can't open it. Everything else,
    /// such as a full phone, may be better the next time.
    private static func canNeverBeRead(_ error: any Error) -> Bool {
        switch error {
        case is CryptoKitError, is HPKE.Errors, is ShareSeal.Failure, is DecodingError: true
        case VideoTranscodeError.unreadable, CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile: true
        default: false
        }
    }
}
