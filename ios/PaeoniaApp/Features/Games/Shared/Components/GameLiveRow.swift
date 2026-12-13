import SwiftUI

/// Centers related activity items, sharing a row only when their full text fits.
/// Larger text stacks the items and lets each status wrap at its natural size.
struct GameLiveRow<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: PaeoniaSpacing.space12) {
                        leading
                        trailing
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    stacked
                }
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.space24)
        .padding(.horizontal, PaeoniaSpacing.space8)
    }

    private var stacked: some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            leading
            trailing
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// An existing portrait and status, with presence independent of progress.
struct GamePresenceLabel: View {
    let player: GamePlayer
    let text: LocalizedStringResource
    let isHere: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space4))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        layout {
            GameAvatar(player: player, isMe: false, size: stacked ? 32 : 24)
                .accessibilityHidden(true)
            Text(text)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(isHere ? .paeoniaTextPrimary : .paeoniaTextTertiary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(isHere ? .gamesPresenceHere : .gamesPresenceAway))
    }
}

/// "Away" under the partner's name while they are out of the game.
struct GamePartnerAwayLabel: View {
    var body: some View {
        Text(.gamesPresenceAwayLabel)
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextTertiary)
            .transition(.opacity)
    }
}

extension View {
    /// The partner's picture while they are out of the game: gray and faded, like their floating avatar
    /// while they are out of the app.
    func gamePartnerAway(_ isAway: Bool) -> some View {
        grayscale(isAway ? 1 : 0).opacity(isAway ? 0.6 : 1)
    }
}
