import SwiftUI
import UIKit

/// The You tab's icon: the person's own photo as a circle. A tab bar never resizes a
/// `UIImage` and tints a template one flat, so the size is baked in here and the
/// image keeps its own colors.
enum MainTabProfileIcon {
    static let diameter: CGFloat = 26

    static func image(from photo: UIImage) -> UIImage {
        let size = CGSize(width: diameter, height: diameter)
        let side = min(photo.size.width, photo.size.height)
        guard side > 0 else { return photo }

        // Fills the circle from the middle of the photo.
        let scale = diameter / side
        let drawn = CGSize(width: photo.size.width * scale, height: photo.size.height * scale)
        let rendered = UIGraphicsImageRenderer(size: size, format: .preferred()).image { _ in
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).addClip()
            photo.draw(in: CGRect(
                x: (diameter - drawn.width) / 2,
                y: (diameter - drawn.height) / 2,
                width: drawn.width,
                height: drawn.height
            ))
        }
        return rendered.withRenderingMode(.alwaysOriginal)
    }
}

extension MainTabView {
    /// Shows the signed-in person's photo on the You tab. A new asset id clears the old
    /// icon first, so a photo never shows for the wrong person, and the tab shows its
    /// symbol while the photo loads or when there is none.
    func loadProfileTabIcon() async {
        guard let assetID = identity.currentProfilePhotoAssetID else {
            profileTabIcon = nil
            profileTabIconAssetID = nil
            return
        }
        if profileTabIconAssetID != assetID {
            profileTabIcon = nil
            profileTabIconAssetID = nil
        }

        let photo: UIImage?
        if let cached = PaeoniaImageMemoryCache.image(for: assetID) {
            photo = cached
        } else if let provider = environmentPhotoProvider ?? ProfilePhotoImageProviderFactory.shared {
            photo = await ProfilePhotoLoader.load(assetID: assetID, provider: provider)
        } else {
            photo = nil
        }
        guard let photo, !Task.isCancelled else { return }

        profileTabIcon = MainTabProfileIcon.image(from: photo)
        profileTabIconAssetID = assetID
    }

    @ViewBuilder
    func tabLabel(for tab: MainTab) -> some View {
        if tab == .settings, let profileTabIcon {
            Label {
                Text(tab.title)
            } icon: {
                Image(uiImage: profileTabIcon).renderingMode(.original)
            }
        } else {
            Label(tab.title, systemImage: tab.systemImage)
        }
    }
}
