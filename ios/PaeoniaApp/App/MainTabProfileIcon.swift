import SwiftUI
import UIKit

/// The You tab's icon: the person's own photo, in their avatar decoration when they wear one,
/// otherwise in a ring drawn the way the other tabs' symbols are, white and then the accent
/// once the tab is selected. A tab bar never resizes a `UIImage` and tints a template one
/// flat, so the size and colors are baked in here and each image keeps its own colors.
struct MainTabProfileIcon {
    struct Source: Hashable {
        let assetID: UUID?
        let decoration: AvatarDecoration
    }

    static let diameter: CGFloat = 26
    static let ringWidth: CGFloat = 1.5
    static let gap: CGFloat = 1.5

    /// What these were drawn from, so a new photo never shows the old one's icon.
    let source: Source
    let unselected: UIImage
    let selected: UIImage

    init(source: Source, photo: UIImage) {
        self.source = source
        if let artwork = source.decoration.image.map({ UIImage(resource: $0) }) {
            let decorated = Self.image(from: photo, decoration: source.decoration, artwork: artwork)
            unselected = decorated
            selected = decorated
        } else {
            unselected = Self.image(from: photo, ring: .white)
            selected = Self.image(from: photo, ring: .paeoniaAccentPrimary)
        }
    }

    private static var canvas: CGRect {
        CGRect(origin: .zero, size: CGSize(width: diameter, height: diameter))
    }

    private static func image(from photo: UIImage, ring: UIColor) -> UIImage {
        let ringRect = canvas.insetBy(dx: ringWidth / 2, dy: ringWidth / 2)
        let photoRect = canvas.insetBy(dx: ringWidth + gap, dy: ringWidth + gap)
        return render { _ in
            let outline = UIBezierPath(ovalIn: ringRect)
            outline.lineWidth = ringWidth
            ring.setStroke()
            outline.stroke()
            draw(photo, in: photoRect)
        }
    }

    /// Shrinks the photo until the decoration's visible band fits the icon, then lays the
    /// artwork over it at the same scale as every other avatar.
    private static func image(from photo: UIImage, decoration: AvatarDecoration, artwork: UIImage) -> UIImage {
        let photoSide = diameter / (1 + 2 * decoration.outset)
        let photoRect = canvas.insetBy(dx: (diameter - photoSide) / 2, dy: (diameter - photoSide) / 2)
        let artworkSide = photoSide * decoration.artworkScale
        let artworkRect = canvas.insetBy(dx: (diameter - artworkSide) / 2, dy: (diameter - artworkSide) / 2)
        return render { context in
            context.cgContext.saveGState()
            draw(photo, in: photoRect)
            context.cgContext.restoreGState()
            artwork.draw(in: artworkRect)
        }
    }

    private static func render(_ actions: (UIGraphicsImageRendererContext) -> Void) -> UIImage {
        UIGraphicsImageRenderer(size: canvas.size, format: .preferred())
            .image(actions: actions)
            .withRenderingMode(.alwaysOriginal)
    }

    /// Fills the circle from the middle of the photo.
    private static func draw(_ photo: UIImage, in rect: CGRect) {
        let side = min(photo.size.width, photo.size.height)
        let scale = side > 0 ? rect.width / side : 1
        let drawn = CGSize(width: photo.size.width * scale, height: photo.size.height * scale)
        UIBezierPath(ovalIn: rect).addClip()
        photo.draw(in: CGRect(
            x: rect.midX - drawn.width / 2,
            y: rect.midY - drawn.height / 2,
            width: drawn.width,
            height: drawn.height
        ))
    }
}

extension MainTabView {
    var profileTabIconSource: MainTabProfileIcon.Source {
        MainTabProfileIcon.Source(
            assetID: identity.currentProfilePhotoAssetID,
            decoration: models.avatarStyling.decorations.own
        )
    }

    /// Shows the signed-in person's photo on the You tab. A new photo clears the old
    /// icon first, so a photo never shows for the wrong person, and the tab shows its
    /// symbol while the photo loads or when there is none.
    func loadProfileTabIcon(_ source: MainTabProfileIcon.Source) async {
        guard let assetID = source.assetID else {
            profileTabIcon = nil
            return
        }
        if profileTabIcon?.source.assetID != assetID {
            profileTabIcon = nil
        }

        let ownerID = try? PaeoniaEncryption.shared.requireIdentity().userID
        let photo: UIImage?
        if let cached = PaeoniaImageMemoryCache.image(for: assetID, ownerID: ownerID) {
            photo = cached
        } else if let provider = environmentPhotoProvider ?? ProfilePhotoImageProviderFactory.shared {
            photo = await ProfilePhotoLoader.load(assetID: assetID, ownerID: ownerID, provider: provider)
        } else {
            photo = nil
        }
        guard let photo, !Task.isCancelled else { return }

        profileTabIcon = MainTabProfileIcon(source: source, photo: photo)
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
