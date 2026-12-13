import SwiftUI

/// How the two picks lined up, as a raised card: the option of a pick-one-of-two
/// question, or the person picked on a partner-choice question. The same pick puts both
/// avatars over it in large type. Different picks split the card, each avatar over its
/// own pick. `PartnerChoiceMatchBanner` adds the bloom and reads the card to VoiceOver
/// as one sentence.
struct PickMatchCard: View {
    let yours: String
    let theirs: String
    /// From the match, not the labels, so two people with the same name still split.
    let isSamePick: Bool
    let participants: DailyChallengeParticipants

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let avatarSize: CGFloat = 44

    private var shadowColor: Color {
        isSamePick ? PaeoniaPalette.petalLight.paeoniaShade(.soft) : .paeoniaShadow.paeoniaShade(.soft)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
        Group {
            if isSamePick {
                samePick
            } else {
                differentPicks
            }
        }
        .padding(PaeoniaSpacing.cardContentPadding)
        .frame(maxWidth: .infinity)
        .background {
            shape
                .fill(
                    LinearGradient(
                        stops: [
                            .init(
                                color: PaeoniaPalette.petalLight.paeoniaShade(isSamePick ? .medium : .subtle),
                                location: 0
                            ),
                            .init(color: .paeoniaSurfacePrimary, location: 0.7),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .shadow(color: shadowColor, radius: 14, y: 6)
        }
        .overlay {
            shape.strokeBorder(
                isSamePick
                    ? PaeoniaPalette.petalLight.paeoniaShade(.strong)
                    : Color.paeoniaTextPrimary.paeoniaShade(.faint),
                lineWidth: isSamePick ? PaeoniaRadius.strokeEmphasis : PaeoniaRadius.strokeHairline
            )
        }
    }

    private var samePick: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            HStack(spacing: PaeoniaSpacing.space8) {
                yourAvatar
                partnerAvatar
            }
            VStack(spacing: PaeoniaSpacing.space4) {
                Text(.dailyChallengeMatchBothPickedHeading)
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaOrnament)
                Text(verbatim: yours)
                    .font(PaeoniaTypography.collectionHeroTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var differentPicks: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: PaeoniaSpacing.space12))
        return layout {
            side(yourAvatar, name: Text(.dailyChallengeMatchYouLabel), option: yours)
            Rectangle()
                .fill(Color.paeoniaTextPrimary.paeoniaShade(.subtle))
                .frame(
                    width: stacked ? nil : PaeoniaRadius.strokeHairline,
                    height: stacked ? PaeoniaRadius.strokeHairline : nil
                )
            side(partnerAvatar, name: Text(verbatim: participants.partnerName), option: theirs)
        }
        // So the divider stretches to the taller side and no further.
        .fixedSize(horizontal: false, vertical: true)
    }

    private func side(_ avatar: some View, name: Text, option: String) -> some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            avatar
            name
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: option)
                .font(PaeoniaTypography.collectionTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var yourAvatar: some View {
        PaeoniaCoupleAvatar(
            mediaAssetID: participants.currentProfilePhotoAssetID,
            name: participants.currentDisplayName ?? String(localized: .dailyChallengeMatchYouLabel),
            tint: .paeoniaMe,
            size: avatarSize,
            isCurrentUser: true
        )
    }

    private var partnerAvatar: some View {
        PaeoniaCoupleAvatar(
            mediaAssetID: participants.partnerProfilePhotoAssetID,
            name: participants.partnerName,
            tint: .paeoniaPartner,
            size: avatarSize,
            isCurrentUser: false
        )
    }
}
