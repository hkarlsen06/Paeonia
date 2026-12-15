import Foundation
import UIKit

/// A local, protected thumbnail used only by the signed-in app's foreground banners.
nonisolated protocol PartnerAvatarSharing: Sendable {
    /// Stages the partner's photo, or removes the staged one when `assetID` is nil
    /// because the partner has no photo. Returns false when the photo could not be
    /// downloaded, so the caller can try again.
    @discardableResult
    func cachePartnerAvatar(assetID: UUID?) async -> Bool
    func clear() async
}

actor PartnerAvatarSharingService: PartnerAvatarSharing {
    /// Foreground banners need only a small JPEG.
    nonisolated static let maxPixelSize = 256
    private let imageProvider: any ProfilePhotoImageProviding
    private let containerURL: URL?
    /// Changes with every request and with `clear()`. Only the newest request
    /// writes, so a download that finishes late never brings back a photo that
    /// was removed, replaced, or cleared by a privacy purge.
    private var generation: UInt64 = 0

    init(
        imageProvider: any ProfilePhotoImageProviding,
        containerURL: URL? = PaeoniaAppGroup.avatarContainer
    ) {
        self.imageProvider = imageProvider
        self.containerURL = containerURL
    }

    @discardableResult
    func cachePartnerAvatar(assetID: UUID?) async -> Bool {
        guard let fileURL = avatarFileURL else {
            return true
        }
        generation &+= 1
        let requestedGeneration = generation
        // A removed photo must not keep showing on alerts and banners.
        guard let assetID else {
            try? FileManager.default.removeItem(at: fileURL)
            return true
        }

        let partnerID = try? PaeoniaEncryption.shared.requireIdentity().partnerID
        guard let data = await imageProvider.profilePhotoData(for: assetID, ownerID: partnerID) else {
            if requestedGeneration == generation { try? FileManager.default.removeItem(at: fileURL) }
            return false
        }
        let jpeg = await MemoryImageDecoding.downsample(data, maxPixelSize: Self.maxPixelSize)?
            .jpegData(compressionQuality: 0.85)
        // A newer request or a purge took over while this one downloaded.
        guard requestedGeneration == generation, !Task.isCancelled else {
            return true
        }
        // A file that does not decode is not worth a retry, and the old photo must not stay.
        guard let jpeg else {
            try? FileManager.default.removeItem(at: fileURL)
            return true
        }

        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard let containerURL else { return false }
        do {
            try WidgetProjection.write(jpeg, to: fileURL, in: containerURL)
            return true
        } catch {
            try? FileManager.default.removeItem(at: fileURL)
            return false
        }
    }

    // Actor isolation satisfies the protocol's `async` requirement without the
    // keyword; the body has nothing to await.
    func clear() {
        generation &+= 1
        guard let containerURL, let fileURL = avatarFileURL else { return }
        try? WidgetProjectionKeychain.previews(in: containerURL).remove()
        try? FileManager.default.removeItem(at: fileURL)
    }

    private var avatarFileURL: URL? {
        containerURL?.appendingPathComponent(PaeoniaAppGroup.communicationPartnerAvatarPath)
    }
}

nonisolated enum PartnerAvatarSharingServiceFactory {
    static let shared: (any PartnerAvatarSharing)? = makeLive()

    static func makeDefault() -> (any PartnerAvatarSharing)? {
        shared
    }

    private static func makeLive() -> (any PartnerAvatarSharing)? {
        guard let imageProvider = ProfilePhotoImageProviderFactory.shared else {
            return nil
        }
        return PartnerAvatarSharingService(imageProvider: imageProvider)
    }
}
