import Foundation
import UniformTypeIdentifiers
import notify

/// Hands what the person sends to the app, sealed. Paeonia writes nothing readable on the way. iOS makes a readable
/// copy in the share menu's own temporary folder when it can't open a file where it lies, and deletes it when the
/// reading ends. If iOS closes the menu before that, the copy goes the next time the menu opens ten minutes later or
/// more (`SharedContent.removeLeftovers`).
enum SharePacker {
    static func handOver(
        _ content: SharedContent, as parcel: SharedParcel, through door: ShareDoor, in folder: ShareFolder
    ) async throws {
        var parcel = parcel
        if parcel.places.contains(where: \.isChat) { parcel.text = content.text }
        parcel.items = content.media.map { $0.isVideo ? .video : .photo }
        let sources = content.media.map {
            Source(provider: $0.provider, isVideo: $0.isVideo, videoLimit: parcel.videoLimit)
        }
        let writer = ParcelWriter(parcel: parcel, door: door, folder: folder)
        let sending = Task {
            try await writer.handOver { index, sealer in try await sources[index].fill(sealer) }
        }
        // iOS gives a little more time when the person leaves the other app in the middle, and says when it ends.
        let activity = ShareActivity { sending.cancel() }
        defer { activity.end() }
        try await withTaskCancellationHandler { try await sending.value } onCancel: { sending.cancel() }
        notify_post(ShareFolder.notification)
        ShareWake.request(for: parcel.id)
    }
}

nonisolated private struct Source: @unchecked Sendable {
    let provider: NSItemProvider
    let isVideo: Bool
    let videoLimit: SharedParcel.VideoLimit

    func fill(_ sealer: ShareSeal.Sealer) async throws {
        guard isVideo else {
            return try await provider.withFile(.image) { file in
                if let picture = try HandedPicture.unarchived(file) {
                    try sealer.append(picture)
                } else {
                    try sealer.append(contentsOf: file)
                }
            }
        }
        try await provider.withFile(.movie) { file in
            try await VideoTranscoder.transcode(file, maxDurationMs: videoLimit.rawValue) {
                try sealer.append($0)
            }
        }
    }
}

/// Keeps the extension running while it seals.
nonisolated private final class ShareActivity: Sendable {
    private let done = DispatchSemaphore(value: 0)

    init(expired: @escaping @Sendable () -> Void) {
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Sealing what is shared") { [done] isExpired in
            if isExpired { expired() } else { done.wait() }
        }
    }

    func end() { done.signal() }
}
