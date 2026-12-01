import SwiftUI
import UIKit

/// The You tab's icon: the person's own photo in a ring, drawn the way the other tabs'
/// symbols are, white and then the accent once the tab is selected. A tab bar never
/// resizes a `UIImage` and tints a template one flat, so the size and both colors are
/// baked in here and each image keeps its own colors.
struct MainTabProfileIcon {
    static let diameter: CGFloat = 26
    static let ringWidth: CGFloat = 1.5
    static let gap: CGFloat = 1.5

    /// The photo these were drawn from, so a new photo never shows the old one's icon.
    let assetID: UUID
    let unselected: UIImage
    let selected: UIImage

    init(assetID: UUID, photo: UIImage) {
        self.assetID = assetID
        unselected = Self.image(from: photo, ring: .white)
        selected = Self.image(from: photo, ring: .paeoniaAccentPrimary)
    }

    private static func image(from photo: UIImage, ring: UIColor) -> UIImage {
        let size = CGSize(width: diameter, height: diameter)
        let ringRect = CGRect(origin: .zero, size: size).insetBy(dx: ringWidth / 2, dy: ringWidth / 2)
        let photoRect = CGRect(origin: .zero, size: size).insetBy(dx: ringWidth + gap, dy: ringWidth + gap)

        // Fills the inner circle from the middle of the photo.
        let side = min(photo.size.width, photo.size.height)
        let scale = side > 0 ? photoRect.width / side : 1
        let drawn = CGSize(width: photo.size.width * scale, height: photo.size.height * scale)
        let rendered = UIGraphicsImageRenderer(size: size, format: .preferred()).image { _ in
            let outline = UIBezierPath(ovalIn: ringRect)
            outline.lineWidth = ringWidth
            ring.setStroke()
            outline.stroke()

            UIBezierPath(ovalIn: photoRect).addClip()
            photo.draw(in: CGRect(
                x: photoRect.midX - drawn.width / 2,
                y: photoRect.midY - drawn.height / 2,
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
            return
        }
        if profileTabIcon?.assetID != assetID {
            profileTabIcon = nil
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

        profileTabIcon = MainTabProfileIcon(assetID: assetID, photo: photo)
    }

    @ViewBuilder
    func tabLabel(for tab: MainTab) -> some View {
        if tab == .settings, let profileTabIcon {
            Label {
                Text(tab.title)
            } icon: {
                let isSelected = selection.wrappedValue == tab
                Image(uiImage: isSelected ? profileTabIcon.selected : profileTabIcon.unselected)
                    .renderingMode(.original)
            }
        } else {
            Label(tab.title, systemImage: tab.systemImage)
        }
    }
}
