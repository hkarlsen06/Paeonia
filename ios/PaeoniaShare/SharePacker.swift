import Foundation
import UniformTypeIdentifiers
import notify

/// Hands what the person sends to the app. The photo, the video or the text never lies readable anywhere on the way.
enum SharePacker {
    static func handOver(
        _ content: SharedContent, as parcel: SharedParcel, through door: ShareDoor, in folder: ShareFolder
    ) async throws {
        var parcel = parcel
        var sources: [Source] = []
        switch content {
        case let .text(text): parcel.text = text
        case let .media(media):
            sources = media.map { Source(provider: $0.provider, isVideo: $0.isVideo) }
            parcel.items = media.map { $0.isVideo ? .video : .photo }
        }
        let writer = ParcelWriter(parcel: parcel, door: door, folder: folder)
        let sending = Task { [sources] in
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

    func fill(_ sealer: ShareSeal.Sealer) async throws {
        guard isVideo else {
            return try await provider.withFile(.image) { try sealer.append(contentsOf: $0) }
        }
        try await provider.withFile(.movie) { file in
            try await VideoTranscoder.transcode(file, maxDurationMs: SharedMedia.Use.chat.longest) {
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
