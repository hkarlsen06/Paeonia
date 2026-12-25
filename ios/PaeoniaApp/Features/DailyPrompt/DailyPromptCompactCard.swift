import SwiftUI

/// Today's question on Us once this person has answered it: one card for the rest of the day that
/// fills in as the two answer. It waits for the partner, then says that they answered, and once
/// this person has opened the answer it holds what both said (`DailyQuestionExchange`). The
/// answer stays until the next question. When this person hides it, the card says only that the
/// partner answered.
///
/// It is a card as the others on Us: the envelope stands where they have their round icon, and
/// every line starts where theirs do. The envelope stays sealed until the partner's answer can be
/// read. `DailyPromptCard` draws it on the spot this leaves for it. Reacting and writing happen in
/// the chat, which the card opens.
struct DailyPromptCompactCard: View {
    let state: DailyChallengeCardState
    let copy: DailyPromptCardCopy
    let people: DailyPromptPeople
    var zoomNamespace: Namespace.ID?
    var onAnswer: () -> Void
    var onOpenPartnerQuestion: (UUID) -> Void

    @Environment(DailyReplyModel.self) private var reply: DailyReplyModel?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
            // An answer or a message that waits counts in the Chats badge, so the card wears its edge.
            PaeoniaCard(
                padding: PaeoniaSpacing.space12, surface: copy.hasUnopenedAnswer || hasMessage ? .attention : .tile
            ) {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                    content
                        .narrowsToHomeTiles(.trailing)
                    if hasButton { actionButton }
                }
            }
            .hidesExchangeOnHold(state.exchange)

            LockedPartnerQuestionRows(
                state: state,
                partnerName: copy.partnerName,
                partnerPhotoAssetID: people.partner.photoAssetID,
                zoomNamespace: zoomNamespace,
                onOpen: onOpenPartnerQuestion
            )
        }
        .refreshesExchange(state.exchange, with: reply)
    }

    private var hasMessage: Bool {
        state.exchange?.hasUnreadMessage == true || copy.hasHiddenMessage
    }

    /// Without a button the card itself opens what is behind it, and has a chevron.
    private var hasButton: Bool {
        state.exchange == nil && state.hiddenExchange == nil && !copy.waitsForPartner
    }

    /// Everything but the button is one tap that opens what is behind the card.
    private var content: some View {
        Button(action: open) {
            // Both sides center on all the words between them, as on the visit's card.
            HStack(alignment: .dailyPromptCardSides, spacing: PaeoniaSpacing.space12) {
                DailyPromptEnvelopeSpot(width: DailyPromptCardColumns.envelope, shape: .compact)
                    .frame(width: DailyPromptCardColumns.icon)
                words
                if !hasButton {
                    Image(systemName: "chevron.right")
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(.paeoniaTextTertiary)
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: spokenWords))
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityHint(hasButton ? Text(verbatim: "") : Text(copy.actionTitle))
        .accessibilityActions {
            if state.exchange != nil {
                Button(.dailyPromptCardHideAction) { reply?.hideUntilTomorrow() }
            }
        }
        .accessibilityIdentifier(
            state.exchange != nil || hasButton ? "home.dailyPrompt.question" : "home.dailyPrompt.action"
        )
    }

    /// Every line of the card, from what it is to the last thing said.
    private var words: some View {
        // At accessibility sizes the card can be taller than the screen. There the sides stay with
        // the title, so the envelope is in view with the first words when it opens.
        let sidesFollowTitle = dynamicTypeSize.isAccessibilitySize
        return VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            heading
                .alignmentGuide(.dailyPromptCardSides) { $0[VerticalAlignment.center] }
            DailyPromptCardRow(hasUnreadDot: copy.hasHiddenMessage) {
                ZStack(alignment: .topLeading) {
                    if let exchange = state.exchange {
                        DailyExchangeAnswer(exchange: exchange, partner: people.partner)
                            .changesWords("exchange", reduceMotion: reduceMotion)
                    } else {
                        progress
                            .changesWords(spokenWords, reduceMotion: reduceMotion)
                    }
                }
            }
            if let exchange = state.exchange {
                // No empty line, or the sides would center on it too.
                if exchange.since != .nothing {
                    DailyExchangeSinceRow(since: exchange.since, people: people)
                        .transition(.opacity)
                }
                if state.showsHidingTip {
                    Text(.dailyPromptCardHideTip)
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .alignmentGuide(.dailyPromptCardSides) { dimensions in
            sidesFollowTitle ? dimensions[.dailyPromptCardSides] : dimensions[VerticalAlignment.center]
        }
    }

    /// What this card is and the question's short title.
    private var heading: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            Text(.dailyChallengeHomeActiveTitle)
                .font(.subheadline)
                .foregroundStyle(.paeoniaTextSecondary)
                // The quietest line keeps to one, so the largest text has room for the answer.
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let shortPrompt = state.todayPrompt {
                // Which question it is. After a long day an answer alone may mean nothing.
                Text(verbatim: shortPrompt)
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
            }
        }
    }

    /// Who has answered, and nothing of what they said.
    private var progress: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            ForEach(lines, id: \.words) { line in
                AuthorLine(line.author, Text(verbatim: line.words), spoken: line.words)
            }
        }
        .font(PaeoniaTypography.body)
        .foregroundStyle(.paeoniaTextSecondary)
    }

    private var lines: [(author: LineAuthor, words: String)] {
        let partnerAnswered = String(localized: .dailyChallengeHomePartnerAnsweredTitle(copy.partnerName))
        if copy.hasHiddenMessage {
            return [(people.partner, String(localized: .homeUnreadChatsHiddenPreview))]
        }
        return switch state.completeFollowUp {
        case .waitingForPartner:
            [(people.me, String(localized: .dailyPromptCardWaitingMessage(copy.partnerName)))]
        case .earlierQuestionsToAnswer:
            [
                (people.me, String(localized: .dailyPromptCardYouAnsweredTitle)),
                (
                    people.partner,
                    String(localized: .dailyChallengeHomeCompletePartnerAnsweredMessage(copy.partnerName))
                ),
            ]
        case .bothAnswered where state.isOwnAnswerUnsent:
            [
                (people.partner, partnerAnswered),
                (people.me, String(localized: .dailyPromptCardYoursNotSentMessage)),
            ]
        case .bothAnswered:
            [(people.partner, partnerAnswered)]
        }
    }

    private var spokenWords: String {
        if let exchange = state.exchange {
            return DailyExchangeSpeech.joining([
                exchange.spokenAnswer(partnerName: copy.partnerName),
                exchange.since.spoken(partnerName: copy.partnerName),
                state.showsHidingTip ? String(localized: .dailyPromptCardHideTip) : nil,
            ])
        }
        return DailyExchangeSpeech.joining(
            [String(localized: .dailyChallengeHomeActiveTitle), state.todayPrompt] + lines.map(\.words)
        )
    }

    private var actionButton: some View {
        Button(action: onAnswer) {
            // A container that stays, so only the words change and not the button.
            ZStack {
                Text(copy.actionTitle)
                    .changesWords(String(localized: copy.actionTitle), reduceMotion: reduceMotion)
            }
        }
        .buttonStyle(PaeoniaProminenceButtonStyle(isProminent: !copy.isReviewAction))
        .accessibilityIdentifier("home.dailyPrompt.action")
    }

    /// An opened answer is in the chat, also when its words are hidden here. The chat opens over Us.
    private func open() {
        if DailyPromptCardCopy.opensChat(state), let reply { reply.open() } else { onAnswer() }
    }
}

/// Whose words the card shows. A small avatar says it instead of a name.
nonisolated struct DailyPromptPeople {
    let me: LineAuthor
    let partner: LineAuthor
}

private enum DailyPromptCardColumns {
    /// As wide as `HomeCardIcon`.
    static let icon: CGFloat = 32
    /// Centered on the round icon's column. An envelope looks smaller than a circle as wide as it.
    static let envelope: CGFloat = 36
    static let dot: CGFloat = 8
}

private extension VerticalAlignment {
    /// Where the envelope and the chevron stand beside the words.
    nonisolated enum DailyPromptCardSides: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[VerticalAlignment.center]
        }
    }

    nonisolated static let dailyPromptCardSides = VerticalAlignment(DailyPromptCardSides.self)
}

/// A line under the title, with a dot at its end while the partner's message in it is unread.
struct DailyPromptCardRow<Words: View>: View {
    let hasUnreadDot: Bool
    @ViewBuilder let words: Words

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            words.frame(maxWidth: .infinity, alignment: .leading)
            if hasUnreadDot {
                Circle()
                    .fill(.paeoniaAccentPrimary)
                    .frame(width: DailyPromptCardColumns.dot, height: DailyPromptCardColumns.dot)
            }
        }
    }
}
