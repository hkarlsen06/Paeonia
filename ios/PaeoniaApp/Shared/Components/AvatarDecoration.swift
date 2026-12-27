import SwiftUI

nonisolated enum AvatarDecoration: String, Codable, CaseIterable, Sendable {
    case none, peony, ribbon, moon, candy
    case mischief, flame, rose, woodland, cosy, silver, halloween, christmas, winter
    case paint, jelly, racing, hearts, easter, norway, wildflowers, newyear, pride

    /// The largest frame extends this far beyond the photo. Reserve room for nearby content.
    static let maximumOutset: CGFloat = 0.28

    var title: LocalizedStringResource {
        switch self {
        case .none: .avatarDecorationNone
        case .peony: .avatarDecorationPeony
        case .ribbon: .avatarDecorationRibbon
        case .moon: .avatarDecorationMoon
        case .candy: .avatarDecorationCandy
        case .mischief: .avatarDecorationMischief
        case .flame: .avatarDecorationFlame
        case .rose: .avatarDecorationRose
        case .woodland: .avatarDecorationWoodland
        case .cosy: .avatarDecorationCosy
        case .silver: .avatarDecorationSilver
        case .halloween: .avatarDecorationHalloween
        case .christmas: .avatarDecorationChristmas
        case .winter: .avatarDecorationWinter
        case .paint: .avatarDecorationPaint
        case .jelly: .avatarDecorationJelly
        case .racing: .avatarDecorationRacing
        case .hearts: .avatarDecorationHearts
        case .easter: .avatarDecorationEaster
        case .norway: .avatarDecorationNorway
        case .wildflowers: .avatarDecorationWildflowers
        case .newyear: .avatarDecorationNewyear
        case .pride: .avatarDecorationPride
        }
    }

    @MainActor var image: ImageResource? {
        switch self {
        case .none: nil
        case .peony: .avatarFramePeony
        case .ribbon: .avatarFrameRibbon
        case .moon: .avatarFrameMoon
        case .candy: .avatarFrameCandy
        case .mischief: .avatarFrameMischief
        case .flame: .avatarFrameFlame
        case .rose: .avatarFrameRose
        case .woodland: .avatarFrameWoodland
        case .cosy: .avatarFrameCosy
        case .silver: .avatarFrameSilver
        case .halloween: .avatarFrameHalloween
        case .christmas: .avatarFrameChristmas
        case .winter: .avatarFrameWinter
        case .paint: .avatarFramePaint
        case .jelly: .avatarFrameJelly
        case .racing: .avatarFrameRacing
        case .hearts: .avatarFrameHearts
        case .easter: .avatarFrameEaster
        case .norway: .avatarFrameNorway
        case .wildflowers: .avatarFrameWildflowers
        case .newyear: .avatarFrameNewyear
        case .pride: .avatarFramePride
        }
    }

    /// Align the middle of each frame's band with the photo edge, covering its border.
    /// Scales use measured band diameters in the centered 1024px canvases.
    var artworkScale: CGFloat {
        switch self {
        case .none: 1
        case .peony: 1_024 / 770
        case .ribbon: 1_024 / 760
        case .moon: 1_024 / 740
        case .candy: 1_024 / 740
        case .mischief: 1.59441
        case .flame: 1.66248
        case .rose: 1.67140
        case .woodland: 1.62090
        case .cosy: 1.72128
        case .silver: 1.51091
        case .halloween: 1.63189
        case .christmas: 1.66898
        case .winter: 1.62578
        case .paint: 2.21086
        case .jelly: 2.09635
        case .racing: 2.00480
        case .hearts: 2.16340
        case .easter: 2.14335
        case .norway: 2.14670
        case .wildflowers: 2.46577
        case .newyear: 2.07267
        case .pride: 2.21269
        }
    }

    /// Rounded up from the centered artwork's measured opaque bounds.
    var outset: CGFloat {
        switch self {
        case .none: 0
        case .peony, .ribbon, .moon, .candy: 0.12
        case .mischief: 0.12
        case .flame: 0.28
        case .rose: 0.20
        case .woodland: 0.15
        case .cosy: 0.16
        case .silver: 0.04
        case .halloween: 0.15
        case .christmas: 0.23
        case .winter: 0.13
        case .paint: 0.19
        case .jelly: 0.14
        case .racing: 0.12
        case .hearts: 0.17
        case .easter: 0.17
        case .norway: 0.19
        case .wildflowers: 0.28
        case .newyear: 0.16
        case .pride: 0.19
        }
    }

    /// Rounded up from the artwork's top alpha bounds, relative to the photo diameter. `outset` is the
    /// widest reach on any side, so it can be more than the artwork reaches upward.
    var topOutset: CGFloat {
        switch self {
        case .none: 0
        case .silver: 0.03
        case .candy: 0.07
        case .halloween: 0.08
        case .peony: 0.09
        case .jelly: 0.11
        case .mischief, .moon, .racing, .ribbon: 0.12
        case .cosy, .newyear, .winter: 0.13
        case .woodland: 0.14
        case .easter, .hearts, .norway: 0.15
        case .rose: 0.17
        case .paint: 0.18
        case .christmas, .pride: 0.19
        case .wildflowers: 0.25
        case .flame: 0.27
        }
    }

    /// Rounded up from the artwork's bottom alpha bounds, relative to the photo diameter.
    var bottomOutset: CGFloat {
        switch self {
        case .none, .peony, .ribbon, .moon, .candy, .mischief, .flame, .silver: 0
        case .winter: 0.04
        case .rose, .christmas: 0.05
        case .halloween, .jelly: 0.06
        case .woodland: 0.09
        case .racing: 0.12
        case .cosy, .newyear: 0.13
        case .easter: 0.14
        case .paint, .hearts, .norway: 0.15
        case .pride: 0.17
        case .wildflowers: 0.27
        }
    }

    /// How far the artwork reaches past the photo at each side, level with the heart between two
    /// portraits, relative to the photo diameter. Measured from the artwork.
    var sideOutsets: (left: CGFloat, right: CGFloat) {
        switch self {
        case .none: (0, 0)
        case .peony: (0.05, 0.06)
        case .ribbon: (0.09, 0.04)
        case .moon, .candy: (0.05, 0.05)
        case .mischief: (0.03, 0.04)
        case .flame: (0.23, 0.02)
        case .rose: (0.18, 0.10)
        case .woodland: (0.14, 0.08)
        case .cosy: (0.15, 0.15)
        case .silver: (0.03, 0.02)
        case .halloween: (0.14, 0.10)
        case .christmas: (0.22, 0.08)
        case .winter: (0.12, 0.09)
        case .paint: (0.18, 0.16)
        case .jelly: (0.13, 0.13)
        case .racing: (0.11, 0.11)
        case .hearts: (0.16, 0.16)
        case .easter: (0.15, 0.17)
        case .norway: (0.16, 0.18)
        case .wildflowers: (0.27, 0.25)
        case .newyear: (0.15, 0.13)
        case .pride: (0.17, 0.17)
        }
    }

    func noteClearance(photoSize: CGFloat) -> CGFloat {
        photoSize * outset
    }
}

nonisolated struct CoupleAvatarDecorations: Equatable, Sendable {
    var own: AvatarDecoration = .none
    var partner: AvatarDecoration = .none
}

/// The frame overlaps the photo's border. Story controls are drawn separately above it.
struct AvatarDecorationArtwork: View {
    let decoration: AvatarDecoration
    let size: CGFloat

    var body: some View {
        if let image = decoration.image {
            Image(image)
                .resizable()
                .accessibilityHidden(true)
                .scaledToFit()
                .frame(width: size * decoration.artworkScale, height: size * decoration.artworkScale)
                .frame(width: size, height: size)
                .allowsHitTesting(false)
        }
    }
}
