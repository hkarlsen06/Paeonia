import SwiftUI
import UIKit

/// The memory page's frame, which reaches up under the navigation bar, and how much of its top
/// the status bar and the bar's buttons cover.
struct MemoryDetailViewport {
    let size: CGSize
    let topInset: CGFloat
    /// The system's side margins.
    let margins: EdgeInsets

    /// `proxy` is read outside the scroll view that reaches under the bar. Inside it the top inset is 0.
    init(in proxy: GeometryProxy) {
        topInset = proxy.safeAreaInsets.top
        size = CGSize(width: proxy.size.width, height: proxy.size.height + topInset)
        margins = proxy.contentMargins(for: .container, edges: .horizontal)
    }

    /// 3:4 across the width, the shape of a phone camera's photo, short enough that the title and
    /// notes under the photos show too. Whole points, so the photo's bottom edge is sharp.
    var photoHeight: CGFloat {
        min(size.width * 4 / 3, size.height * 0.85).rounded(.down)
    }

    /// Keeps a photo's Live and video badges clear of the bar's buttons and off the photo's bottom edge.
    var badgeInsets: EdgeInsets {
        EdgeInsets(
            top: topInset + PaeoniaSpacing.space8,
            leading: margins.leading,
            bottom: PaeoniaSpacing.space16,
            trailing: margins.trailing
        )
    }
}

/// A light blur behind the status bar, so its white text stays readable on a bright photo and over
/// notes that scroll up. It thins out all the way down past the bar's buttons, so no edge shows.
struct MemoryStatusBarBlur: View {
    /// Eased at both ends. Two stops alone leave a visible line where the blur starts to thin.
    private static let fade = Gradient(stops: (0...12).map { step in
        let location = Double(step) / 12
        let eased = location * location * (3 - 2 * location)
        return .init(color: .black.opacity(0.7 * (1 - eased)), location: location)
    })

    /// The status bar and the navigation bar together.
    let topInset: CGFloat

    var body: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .mask {
                LinearGradient(gradient: Self.fade, startPoint: .top, endPoint: .bottom)
            }
            .frame(height: topInset * 1.2)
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
