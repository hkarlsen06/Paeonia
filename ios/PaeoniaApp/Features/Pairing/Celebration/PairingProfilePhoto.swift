import Foundation
import SwiftUI
import UIKit

/// One person's profile photo for the pairing celebration.
///
/// It fetches and decodes a photo once per asset, so views never decode image
/// data in `body`. A photo that is already shown stays on screen while a new one
/// loads, and loading the same asset again does nothing. The photo only clears
/// when the person no longer has one.
@Observable
final class PairingProfilePhoto {
    private(set) var image: UIImage?
    /// True from the moment a photo is requested until it is shown or the
    /// first try fails. A failed photo is tried again while the view is shown.
    private(set) var isLoading = false

    /// The asset `image` was decoded from. Nil while `image` is the stand-in.
    @ObservationIgnored private var shownAssetID: UUID?

    /// Right after pairing the partner's phone may take a second or two to share the
    /// photo, and the reveal comes about three seconds in, so the first tries come quickly.
    static let retryDelays: [Duration] = [
        .milliseconds(400), .milliseconds(600), .seconds(1), .seconds(2), .seconds(5), .seconds(15), .seconds(30),
        .seconds(60)
    ]

    /// `standIn` is a photo of the same person this phone already holds, such as the one on
    /// the invitation the joiner opened. It shows at once and the real photo replaces it.
    func load(assetID: UUID?, provider: (any ProfilePhotoImageProviding)?, standIn: Data? = nil) async {
        if image == nil, let standIn,
           let decoded = await MemoryImageDecoding.downsample(
               standIn, maxPixelSize: MemoryImageDecoding.uploadedPhotoMaxPixelSize
           ) {
            guard !Task.isCancelled else {
                return
            }
            image = image ?? decoded
        }

        guard let assetID else {
            // The partner's profile can arrive after the stand-in.
            if standIn == nil {
                image = nil
            }
            shownAssetID = nil
            isLoading = false
            return
        }

        guard let provider, assetID != shownAssetID || image == nil else {
            isLoading = false
            return
        }

        isLoading = image == nil
        // The celebration stops waiting after the first failure, and the photo
        // replaces the initials or the stand-in when a later try gets it.
        let decoded = await ProfilePhotoRetry.load(delays: Self.retryDelays, onFailure: { isLoading = false }) {
            await Self.decodedImage(for: assetID, provider: provider)
        }
        guard !Task.isCancelled else {
            return
        }

        if let decoded {
            image = decoded
            shownAssetID = assetID
        }
        isLoading = false
    }

    /// Decodes off the main actor, so the first frame that shows the photo does not
    /// stall on image decoding.
    private static func decodedImage(
        for assetID: UUID,
        provider: any ProfilePhotoImageProviding
    ) async -> UIImage? {
        guard let data = await provider.profilePhotoData(for: assetID) else {
            return nil
        }

        return await MemoryImageDecoding.downsample(data, maxPixelSize: MemoryImageDecoding.uploadedPhotoMaxPixelSize)
    }
}
