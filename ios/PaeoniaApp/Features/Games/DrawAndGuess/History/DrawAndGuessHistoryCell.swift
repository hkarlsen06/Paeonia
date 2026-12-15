import SwiftUI

/// One finished drawing in the grid: a square picture, the word, and who drew it
/// and when. A filled star shows when this person starred it, and a small badge
/// shows the guesser's reaction. A missed round looks the same as a solved one.
struct DrawAndGuessHistoryCell: View {
    let round: RemoteDrawAndGuessHistoryRound
    /// The partner's name, or "you".
    let drawerName: String
    let isStarred: Bool
    let drawings: GameHistoryDrawings

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            thumbnail
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                Text(DrawAndGuessAnswer.display(round.word))
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                Text(.gamesDrawAndGuessHistoryCellCaption(drawerName, shortDate))
                    .font(PaeoniaTypography.caption)
                    .monospacedDigit()
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PaeoniaSpacing.space4)
            .padding(.bottom, PaeoniaSpacing.space4)
        }
        .padding(PaeoniaSpacing.space8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.paeoniaSurfaceSecondary, in: Self.shape)
        .contentShape(Self.shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private static let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous)

    private var shortDate: String {
        round.date.formatted(.dateTime.day().month(.abbreviated))
    }

    private var accessibilityText: Text {
        let word = DrawAndGuessAnswer.display(round.word)
        return isStarred
            ? Text(.gamesDrawAndGuessHistoryCellStarredA11Y(word, drawerName))
            : Text(.gamesDrawAndGuessHistoryCellA11Y(word, drawerName))
    }

    /// The square keeps its size while the picture loads, so the grid never jumps.
    private var thumbnail: some View {
        GameHistoryThumbnail(
            item: GameDrawingReference(
                assetID: round.drawingMediaAssetID, use: .drawAndGuess(roundID: round.id, drawerID: round.drawerUserID)
            ),
            drawings: drawings
        )
            .overlay(alignment: .topTrailing) {
                if isStarred {
                    badge {
                        Image(systemName: "star.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.paeoniaCelebration)
                            .accessibilityHidden(true)
                    }
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                StoredReactionBadge(target: .drawAndGuessRound(round.id))
                    .padding(PaeoniaSpacing.space8)
            }
            .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
            .animation(PaeoniaMotion.stateChange, value: isStarred)
    }

    private func badge(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(PaeoniaSpacing.space4)
            .frame(minWidth: 24, minHeight: 24)
            .background(.paeoniaBackgroundSecondary.paeoniaShade(.dense), in: Circle())
            .padding(PaeoniaSpacing.space8)
            .accessibilityHidden(true)
    }
}
