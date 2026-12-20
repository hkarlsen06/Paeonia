import SwiftUI

/// A finished game among the messages: one quiet line that opens into the full result.
struct GameChatResultRow: View {
    let card: GameChatResultCard
    let part: GameChatResultCard.Part
    let participants: DailyChallengeParticipants
    let onToggle: () -> Void
    let onReply: () -> Void
    let onRetry: () -> Void
    @ScaledMetric(relativeTo: .caption) private var cardWidth: CGFloat = 300

    var body: some View {
        Group {
            if card.showsDetails {
                // The two cells meet to form a single card, even when the
                // caption wraps. Only the outside corners are rounded.
                content
                    .frame(maxWidth: .infinity)
                    .frame(maxWidth: max(300, cardWidth))
                    .background(.paeoniaSurfaceSecondary, in: shape)
            } else {
                toggle.frame(maxWidth: max(300, cardWidth))
            }
        }
        .padding(.horizontal, PaeoniaSpacing.space12)
        .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
        .frame(maxWidth: .infinity)
    }

    private var shape: UnevenRoundedRectangle {
        let radius = PaeoniaRadius.radius16
        return part == .heading
            ? UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius)
            : UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius)
    }

    @ViewBuilder private var content: some View {
        switch part {
        case .heading:
            toggle
        case .details:
            VStack(spacing: PaeoniaSpacing.space8) {
                GameConversationHeader(
                    result: card.result, participants: participants,
                    loadState: card.loadState, onRetry: onRetry)
                Button(action: onReply) {
                    Label(.dailyChatActionReply, systemImage: "arrowshape.turn.up.left")
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.paeoniaPressableRow)
                .foregroundStyle(.paeoniaAccentPrimary)
                .accessibilityIdentifier("game.conversation.result.reply")
            }
            .padding([.horizontal, .bottom], PaeoniaSpacing.space12)
        }
    }

    private var toggle: some View {
        Button(action: onToggle) { line }
            .buttonStyle(.paeoniaPressableRow)
            .accessibilityValue(toggleValue)
            .accessibilityIdentifier("game.conversation.result.\(card.reference.id.uuidString.lowercased())")
    }

    private var toggleValue: Text {
        if card.isLoading { return Text(.commonLoading) }
        return Text(card.isExpanded ? .gamesConversationResultExpanded : .gamesConversationResultCollapsed)
    }

    /// The day divider above already names the day, so the line shows only the time.
    private var line: some View {
        GameChatResultLine(isExpanded: card.isExpanded, isFilled: !card.showsDetails, isLoading: card.isLoading) {
            Text(.gamesConversationResultTitle)
        } time: {
            Text(card.reference.finishedAt, format: .dateTime.hour().minute())
        }
    }
}

/// The quiet line a finished game, or a run of them, shows among the messages.
struct GameChatResultLine<Title: View, Time: View>: View {
    let isExpanded: Bool
    /// False when the line heads an open result, whose card draws the background.
    let isFilled: Bool
    var isLoading = false
    @ViewBuilder let title: Title
    @ViewBuilder let time: Time
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: PaeoniaSpacing.space4) {
                    HStack(spacing: PaeoniaSpacing.space8) {
                        flag
                        title.foregroundStyle(.paeoniaTextPrimary)
                        disclosure
                    }
                    time.foregroundStyle(.paeoniaTextSecondary)
                }
            } else {
                HStack(spacing: PaeoniaSpacing.space8) {
                    flag
                    title.foregroundStyle(.paeoniaTextPrimary)
                    time.foregroundStyle(.paeoniaTextSecondary)
                    disclosure
                }
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .font(PaeoniaTypography.caption.weight(.semibold))
        .padding(.horizontal, PaeoniaSpacing.space12)
        .padding(.vertical, PaeoniaSpacing.space4)
        .background {
            if isFilled { RoundedRectangle(cornerRadius: PaeoniaRadius.standard).fill(.paeoniaSurfaceSecondary) }
        }
        .padding(.vertical, PaeoniaSpacing.space4)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var flag: some View {
        Image(systemName: "flag.checkered")
            .foregroundStyle(.paeoniaOrnament)
            .accessibilityHidden(true)
    }

    private var disclosure: some View {
        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
            .imageScale(.small)
            .foregroundStyle(.paeoniaTextSecondary)
            .modifier(PaeoniaButtonLoadingModifier(isLoading: isLoading, spinnerColor: .paeoniaAccentPrimary))
            .controlSize(.mini)
            .accessibilityHidden(true)
    }
}
