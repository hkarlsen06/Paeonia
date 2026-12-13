import SwiftUI

/// The score counting up on the reveal. Together: both avatars and the shared total.
/// Against each other: each partner's own total, with the guesser's counting up.
/// This round's points sit above the total that grows.
struct GuessMySpotScoreLine: View {
    let me: GamePlayer
    let partner: GamePlayer
    /// The score with this round's points in it.
    let score: GuessMySpotScore
    let guesserIsMe: Bool
    let points: Int
    /// How many of this round's points have counted up so far.
    let countedPoints: Int
    var isCompact = false

    private var shown: GuessMySpotScore {
        score.counting(points: points, counted: countedPoints, guesserIsMe: guesserIsMe)
    }

    private var finalTotal: Int {
        switch score {
        case let .together(total): total
        case let .against(mine, theirs): guesserIsMe ? mine : theirs
        }
    }

    var body: some View {
        Group {
            switch shown {
            case let .together(total):
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: PaeoniaSpacing.space12) { sharedScore(total) }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: PaeoniaSpacing.space8) { sharedScore(total) }
                }
            case let .against(mine, theirs):
                let scores = columns(mine: mine, theirs: theirs)
                ViewThatFits(in: .horizontal) {
                    if isCompact {
                        HStack(alignment: .bottom, spacing: PaeoniaSpacing.space24) { scores }
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .trailing, spacing: PaeoniaSpacing.space12) { scores }
                }
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(GuessMySpotScoreCapsule.accessibilityText(score, partnerName: partner.name)))
    }

    @ViewBuilder
    private func sharedScore(_ total: Int) -> some View {
        HStack(spacing: -PaeoniaSpacing.space8) {
            avatar(me, tint: .paeoniaMe)
            avatar(partner, tint: .paeoniaPartner)
        }
        VStack(alignment: .trailing, spacing: 0) {
            totalLine(total, grows: true)
            Text(.guessMySpotRevealPointsTogether)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func columns(mine: Int, theirs: Int) -> some View {
        column(me, tint: .paeoniaMe, total: mine, grows: guesserIsMe)
        column(partner, tint: .paeoniaPartner, total: theirs, grows: !guesserIsMe)
    }

    private func column(_ player: GamePlayer, tint: Color, total: Int, grows: Bool) -> some View {
        HStack(alignment: isCompact ? .bottom : .center, spacing: PaeoniaSpacing.space8) {
            avatar(player, tint: tint)
            totalLine(total, grows: grows)
        }
    }

    private func totalLine(_ total: Int, grows: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            if grows, points > 0 {
                Text(.guessMySpotRevealPoints(GuessMySpotText.number(points)))
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaCelebration)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .opacity(countedPoints > 0 ? 1 : 0)
            }
            ZStack(alignment: .trailing) {
                // Reserve the final width so crossing a power of ten cannot change the layout.
                if grows {
                    Text(verbatim: GuessMySpotText.number(finalTotal)).hidden()
                }
                Text(verbatim: GuessMySpotText.number(total))
                    .paeoniaRollingNumber(Double(total))
            }
            .font(PaeoniaTypography.title.monospacedDigit())
            .foregroundStyle(.paeoniaTextPrimary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
    }

    private func avatar(_ player: GamePlayer, tint: Color) -> some View {
        PaeoniaProfilePhotoAvatar(mediaAssetID: player.photoAssetID, name: player.name, tint: tint, size: 32)
    }
}
