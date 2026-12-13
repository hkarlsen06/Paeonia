import SwiftUI

extension EnvironmentValues {
    /// True for the badge of a hub card, which floats over the card's painting.
    @Entry var gameCapsuleIsOnArtwork = false
}

/// Keep both scores beside one another until their full values no longer fit.
struct GameScoreRow<Scores: View>: View {
    @ViewBuilder let scores: Scores

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space8) { scores }
                .fixedSize()
            VStack(spacing: PaeoniaSpacing.space4) { scores }
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
                .padding(.horizontal, PaeoniaSpacing.space12)
        }
        .font(PaeoniaTypography.caption.weight(.semibold))
        .monospacedDigit()
    }
}

/// The look of a game's score or count capsule. On a game screen it is a plum capsule
/// with light text. On a hub card it floats over the painting as Liquid Glass tinted deep
/// plum: the glass's light rim reads on the dark parts of a painting and its dark tint on
/// the bright ones, and the light text keeps more than 4.5:1 inside it.
private struct GameCapsuleStyle: ViewModifier {
    @Environment(\.gameCapsuleIsOnArtwork) private var isOnArtwork

    func body(content: Content) -> some View {
        if isOnArtwork {
            content
                .foregroundStyle(.paeoniaTextPrimary)
                .paeoniaGlassEffect(
                    .regular.tint(Color.paeoniaBackgroundSecondary.paeoniaShade(.dense)),
                    in: Capsule(style: .continuous)
                )
        } else {
            content
                .foregroundStyle(.paeoniaTextPrimary)
                .background(.paeoniaSurfaceSecondary, in: Capsule(style: .continuous))
        }
    }
}

extension View {
    /// Keep the compact score in the middle of a full toolbar target. The
    /// extra room belongs to the link's label so the whole area responds.
    func gameScoreLinkTarget() -> some View {
        frame(minWidth: PaeoniaSpacing.compactButtonHeight, minHeight: PaeoniaSpacing.compactButtonHeight)
            .contentShape(Rectangle())
    }

    /// The capsule's fill and text color. Apply it after the padding.
    func gameCapsuleStyle() -> some View {
        modifier(GameCapsuleStyle())
    }

    /// The color of an icon inside a game capsule.
    func gameCapsuleIconStyle() -> some View {
        foregroundStyle(.paeoniaOrnament)
    }
}
