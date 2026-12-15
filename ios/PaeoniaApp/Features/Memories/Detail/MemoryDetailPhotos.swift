import SwiftUI
import UIKit

/// The memory page's frame, which reaches up under the navigation bar, and how much of its top
/// the status bar and the bar's buttons cover.
struct MemoryDetailViewport {
    let size: CGSize
    let topInset: CGFloat
    /// The system's side margins.
    let margins: EdgeInsets

    /// 9:16 across the width, the shape of a phone's camera and of a call, short enough that the
    /// title under the photos shows too. Whole points, so the photo's bottom edge is on a pixel and
    /// the fade covers a playing Live Photo there to its last row.
    var photoHeight: CGFloat {
        min(size.width * 16 / 9, size.height * 0.85).rounded(.down)
    }

    /// Keeps a photo's Live and video badges clear of the bar's buttons and of the fade.
    var badgeInsets: EdgeInsets {
        EdgeInsets(
            top: topInset + PaeoniaSpacing.space8,
            leading: margins.leading,
            bottom: MemoryPhotoFade.height,
            trailing: margins.trailing
        )
    }
}

/// The bottom of a memory's photos fading into the page, under the page dots and the title.
struct MemoryPhotoFade: View {
    static let height: CGFloat = 140

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: .paeoniaBackgroundPrimary.opacity(0), location: 0),
                .init(color: .paeoniaBackgroundPrimary.paeoniaShade(.strong), location: 0.55),
                .init(color: .paeoniaBackgroundPrimary, location: 1)
            ],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: Self.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A Live Photo playing over and over while the person presses and holds it, as in the Photos app.
/// The whole photo shows, in the shape the carousel loaded it in, so the preview crops neither a
/// sideways photo nor the corner with the person who took it. Its size is read when the preview
/// opens, after the carousel has loaded the photo.
struct MemoryLivePhotoPreview: View {
    static let bounds = CGSize(width: 320, height: 480)

    let media: MemoryMediaSnapshot
    let motionAssetID: UUID
    let provider: (any MemoryMediaImageProviding)?
    let carouselHeight: CGFloat

    var body: some View {
        let loaded = MemoryImageDecoding.cachedImage(
            for: media.mediaAssetID, context: media.mediaContext,
            maxPixelSize: MemoryImageDecoding.maxPixelSize(forHeight: carouselHeight)
        )
        let size = size(of: loaded)
        Group {
            // The carousel's copy, so the preview opens on the photo instead of a placeholder.
            if let loaded {
                Image(uiImage: loaded).resizable().scaledToFill()
            } else {
                MemoryMediaImageView(
                    media: media.media, context: media.mediaContext, provider: provider,
                    height: size.height, cornerRadius: 0, allowsViewing: false
                )
            }
        }
        .overlay { MemoryLivePhotoMotion(motionAssetID: motionAssetID, context: media.mediaContext, loops: true) }
        .frame(width: size.width, height: size.height)
        .clipped()
        .accessibilityHidden(true)
    }

    private func size(of photo: UIImage?) -> CGSize {
        let aspect = photo.map { $0.size.width / max($0.size.height, 1) } ?? 3.0 / 4
        return aspect >= Self.bounds.width / Self.bounds.height
            ? CGSize(width: Self.bounds.width, height: Self.bounds.width / aspect)
            : CGSize(width: Self.bounds.height * aspect, height: Self.bounds.height)
    }
}
