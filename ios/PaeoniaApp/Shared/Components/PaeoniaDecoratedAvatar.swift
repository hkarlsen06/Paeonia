import SwiftUI
import UIKit

/// A recognizable portrait and its chosen artwork, independent of story controls or map placement.
struct PaeoniaDecoratedAvatar: View {
    let mediaAssetID: UUID?
    let name: String
    let tint: Color
    let size: CGFloat
    var decoration: AvatarDecoration = .none
    var selectionRing: Color = .clear
    /// Shows instead of the portrait, inside the same circle and artwork.
    var picture: UIImage?

    var body: some View {
        PaeoniaProfilePhotoAvatar(mediaAssetID: mediaAssetID, name: name, tint: tint, size: size)
            .overlay {
                if let picture {
                    Image(uiImage: picture)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size, height: size)
                        .clipShape(Circle())
                        .overlay { Circle().strokeBorder(tint.paeoniaShade(.dense), lineWidth: 1.5) }
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
            .overlay { Circle().strokeBorder(selectionRing, lineWidth: 3) }
            .overlay { AvatarDecorationArtwork(decoration: decoration, size: size) }
    }
}

/// Resolves a couple member's saved decoration and reserves room for its artwork.
struct PaeoniaCoupleAvatar: View {
    let mediaAssetID: UUID?
    let name: String
    let tint: Color
    let size: CGFloat
    let isCurrentUser: Bool
    var selectionRing: Color = .clear

    @Environment(\.avatarStyling) private var avatarStyling

    private var decoration: AvatarDecoration {
        let decorations = avatarStyling?.decorations ?? CoupleAvatarDecorations()
        return isCurrentUser ? decorations.own : decorations.partner
    }

    var body: some View {
        PaeoniaDecoratedAvatar(
            mediaAssetID: mediaAssetID, name: name, tint: tint,
            size: size, decoration: decoration, selectionRing: selectionRing
        )
        .padding(size * decoration.outset)
    }
}
