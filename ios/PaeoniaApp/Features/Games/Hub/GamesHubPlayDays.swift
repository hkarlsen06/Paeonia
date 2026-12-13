import SwiftUI

/// The top of the hub: the days in a row both partners played a game, and the days they
/// played together in all. The hub shows it once they have played together. A streak
/// under 2 days stays out, since "1 day in a row" says nothing.
struct GamesHubPlayDays: View {
    let playDays: RemoteGamePlayDays

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space8) { facts }
                .fixedSize(horizontal: true, vertical: true)
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) { facts }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("games.hub.playDays")
    }

    @ViewBuilder private var facts: some View {
        if playDays.streak >= 2 {
            fact(.gamesHubPlayDaysStreak(playDays.streak), systemImage: "flame.fill", tint: .paeoniaCelebration)
        }
        fact(.gamesHubPlayDaysTotal(playDays.total), systemImage: "heart.fill", tint: .paeoniaOrnament)
    }

    private func fact(_ text: LocalizedStringResource, systemImage: String, tint: Color) -> some View {
        Label {
            Text(text)
                .foregroundStyle(.paeoniaTextPrimary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
        }
        .font(PaeoniaTypography.caption.weight(.semibold))
        .padding(.horizontal, PaeoniaSpacing.space12)
        .padding(.vertical, PaeoniaSpacing.space4 + PaeoniaSpacing.space2)
        .background(.paeoniaSurfacePrimary, in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius16))
    }
}
