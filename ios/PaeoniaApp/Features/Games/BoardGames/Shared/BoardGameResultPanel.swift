import SwiftUI

/// The result of a finished game: who won, the button for the next game, and a way
/// back to the Games tab. The count is here if a call needs its place in the players row.
/// The panel rises from the bottom when it appears. With Reduce Motion it shows at once.
struct BoardGameResultPanel: View {
    let content: BoardGameResultContent
    let partner: BoardGamePlayerInfo
    let onPrimary: () -> Void

    @Environment(\.boardCountInResult) private var countInResult
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var isTitleFocused: Bool
    @State private var hasRisen = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: PaeoniaRadius.radius28, style: .continuous)
    }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            Text(content.title(partnerName: partner.name))
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($isTitleFocused)
                .accessibilityIdentifier("boardGames.result.title")
            if countInResult {
                BoardGameTogetherCount(result: content, partnerName: partner.name)
            }
            buttons
        }
        .frame(maxWidth: .infinity)
        .padding(PaeoniaSpacing.space20)
        .paeoniaCardSurface(in: shape, fill: Color.paeoniaSurfacePrimary)
        .animation(reduceMotion ? nil : PaeoniaMotion.illustrationEntrance) {
            $0.opacity(hasRisen || reduceMotion ? 1 : 0)
                .offset(y: hasRisen || reduceMotion ? 0 : PaeoniaMotion.entranceRise)
        }
        .task { appear() }
    }

    private var buttons: some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            Button(action: onPrimary) {
                GameContinueLabel(
                    title: content.isMissedEnding ? .boardGamesResultContinue : .boardGamesResultPlayAgain,
                    partnerName: partner.name,
                    continuation: content.continuation
                )
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .accessibilityIdentifier("boardGames.result.primary")
            GamePlaySomethingElseButton()
        }
    }

    /// Reads the whole result once, moves VoiceOver to the title and rises.
    private func appear() {
        guard !hasRisen else { return }
        hasRisen = true
        if UIAccessibility.isVoiceOverRunning {
            isTitleFocused = true
        }
        AccessibilityNotification.Announcement(content.spokenSummary(partnerName: partner.name)).post()
    }
}

#if DEBUG
private struct BoardGameResultPreview: View {
    let content: BoardGameResultContent

    var body: some View {
        BoardGameResultPanel(content: content, partner: BoardGamePreviewData.partner, onPrimary: {})
        .contentMargins(for: .container, edges: .horizontal)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .background(.paeoniaBackgroundSecondary)
        .preferredColorScheme(.dark)
    }
}

#Preview("You won") {
    BoardGameResultPreview(content: BoardGamePreviewData.result())
}

#Preview("Partner won") {
    BoardGameResultPreview(content: BoardGamePreviewData.result(winner: .partner))
}

#Preview("Draw") {
    BoardGameResultPreview(content: BoardGamePreviewData.result(winner: .draw))
}

#Preview("Together") {
    BoardGameResultPreview(content: BoardGamePreviewData.result(playStyle: .together))
}

#Preview("Missed ending") {
    BoardGameResultPreview(content: BoardGamePreviewData.result(winner: .partner, isMissedEnding: true))
}

#Preview("Accessibility size") {
    BoardGameResultPreview(content: BoardGamePreviewData.result())
        .environment(\.dynamicTypeSize, .accessibility3)
}
#endif
