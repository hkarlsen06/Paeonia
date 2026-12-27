import SwiftUI

/// Today's question on Us once this person has answered it, for the rest of the day: the question's
/// short title, and under it the note with the partner's answer. The note's place is an empty outline
/// until the partner has answered. Then the note lies there folded, and it opens once this person has
/// read the answer in the chat (`DailyQuestionExchange`). It lies open until the next question, or
/// folded again when this person hides the words.
///
/// It lies on the page, as the question does while it waits for an answer. A tap opens the chat, where
/// reacting and writing happen.
struct DailyPromptNote: View {
    let state: DailyChallengeCardState
    let copy: DailyPromptCardCopy
    let people: DailyPromptPeople
    /// The partner's answer is here, but the note lands only once the person can see it.
    var isOnItsWay = false
    /// The letter in the open envelope, which the note comes out of.
    var letter: CGRect?
    var zoomNamespace: Namespace.ID?
    var onAnswer: () -> Void
    var onOpenPartnerQuestion: (UUID) -> Void

    @Environment(DailyReplyModel.self) private var reply: DailyReplyModel?
    @Environment(\.homeMapExplorer) private var homeMapExplorer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dailyPromptRoom) private var room

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            Button(action: open) {
                question
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: spokenWords))
            }
            .buttonStyle(.paeoniaPressableCard)
            // An unopened note already says what a tap does.
            .accessibilityHint(face == .unopened ? Text(verbatim: "") : Text(copy.actionTitle))
            .accessibilityActions {
                if let hold { Button(hold.title) { hold.perform(reply) } }
            }
            .accessibilityIdentifier(state.exchange == nil ? "home.dailyPrompt.action" : "home.dailyPrompt.question")
            // It lies on Home's map, so a pinch on it or beside it moves the map.
            .homeMapRows("note", homeMapExplorer)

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

    private var question: some View {
        VStack(spacing: 0) {
            heading
                .padding(.bottom, PaeoniaSpacing.space12)
            note
            if hasLines {
                lines
                    .padding(.top, PaeoniaSpacing.space8)
                    .transition(.opacity)
            }
        }
    }

    private var heading: some View {
        DailyQuestionHeading(label: .dailyChallengeHomeActiveTitle, title: state.todayPrompt)
            .modifier(DailyNoteHeadingArrival())
    }

    // MARK: The note

    private enum Face {
        /// The partner has not answered.
        case awaited
        /// The partner has answered, and this person has not opened it.
        case unopened
        /// This person has hidden the words, or can't open them before their own answer is sent.
        case folded
        case open
    }

    private var face: Face {
        if isOnItsWay { return .awaited }
        if state.exchange != nil { return .open }
        if copy.hasUnopenedAnswer { return .unopened }
        return state.completeFollowUp == .bothAnswered ? .folded : .awaited
    }

    /// Only this person's own hiding can be undone. An answer they can't open yet stays closed.
    private var hold: DailyNoteHold? {
        if face == .open { return .hidesWords }
        return face == .folded && state.hiddenExchange != nil ? .showsWords : nil
    }

    /// A new day's note, and a note that is unfolded, lies a little differently.
    private var tilt: Double {
        DailyNoteTilt.degrees(for: (state.todayPrompt ?? "") + (face == .open ? state.exchange?.answer.text ?? "" : ""))
    }

    /// The note only grows as long as its words break where they did.
    private var scale: CGFloat {
        let words = switch face {
        case .folded: ""
        case .awaited: String(localized: .dailyChallengeHomeCompleteWaitingMessage(copy.partnerName))
        case .unopened: String(localized: copy.actionTitle)
        case .open: state.exchange?.answer.words ?? ""
        }
        guard !words.isEmpty else { return room.scale }
        return room.scale(forLine: DailyNoteFont.lineWidth(of: words, at: dynamicTypeSize) + 2 * DailyNoteFont.margin)
    }

    private var note: some View {
        ZStack(alignment: .top) {
            sheet
                .modifier(DailyNoteFlight(letter: letter, tilt: tilt))
                // As wide as each other, so the old note and the new one share their middle.
                .frame(maxWidth: .infinity)
                .id(face)
                .transition(.asymmetric(
                    insertion: reduceMotion || face == .awaited ? .opacity : .dailyNoteLanding, removal: .opacity
                ))
        }
        .environment(\.dailyPromptRoom.scale, scale)
    }

    @ViewBuilder
    private var sheet: some View {
        switch face {
        case .awaited:
            DailyNote(paper: .outline, tilt: tilt) {
                Text(.dailyChallengeHomeCompleteWaitingMessage(copy.partnerName))
                    .font(PaeoniaTypography.body.scaled(by: scale))
                    .foregroundStyle(.paeoniaTextSecondary)
                    .multilineTextAlignment(.center)
            }
        case .unopened:
            DailyNote(paper: .waiting, tilt: tilt) {
                DailyNoteWords { Text(copy.actionTitle) }
            }
        case .folded:
            DailyNote(paper: .folded, tilt: tilt, hold: hold) {
                DailyNoteAvatar(author: people.partner)
            }
        case .open:
            if let exchange = state.exchange {
                DailyNote(paper: .open, tilt: tilt, hold: hold) {
                    DailyExchangeAnswer(exchange: exchange, partner: people.partner)
                } sticker: {
                    if case let .reacted(emoji) = exchange.since {
                        Text(verbatim: emoji)
                            .font(PaeoniaTypography.title.scaled(by: scale))
                            .fixedSize()
                            .transition(reduceMotion ? .opacity : .paeoniaPop)
                    }
                }
            }
        }
    }

    // MARK: Under the note

    private var hasLines: Bool {
        guard face != .awaited else { return false }
        guard let exchange = state.exchange else { return copy.hasHiddenMessage || state.isOwnAnswerUnsent }
        return exchange.partnerReaction != nil || exchange.since.hasLine || state.showsHidingTip
    }

    /// What has happened since, in at most a line each.
    private var lines: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            if let exchange = state.exchange {
                if let reaction = exchange.partnerReaction {
                    AuthorLine(
                        people.partner, Text(.dailyPromptCardPartnerReacted(reaction)),
                        spoken: String(localized: .dailyPromptCardPartnerReacted(reaction)), textStyle: .subheadline
                    )
                    .font(.subheadline)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .transition(.opacity)
                }
                if exchange.since.hasLine {
                    DailyExchangeSinceRow(since: exchange.since, people: people)
                        .transition(.opacity)
                }
                if state.showsHidingTip {
                    Text(.dailyPromptCardHideTip)
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            } else if copy.hasHiddenMessage {
                DailyExchangeMessage(
                    author: people.partner, words: Text(.homeUnreadChatsHiddenPreview),
                    spoken: String(localized: .homeUnreadChatsHiddenPreview)
                )
            } else {
                Text(.dailyPromptCardYoursNotSentMessage)
                    .font(.subheadline)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(DailyNoteHeadingArrival())
    }

    // MARK: VoiceOver

    /// Everything in one element, with words for what the note only shows.
    private var spokenWords: String {
        if let exchange = state.exchange {
            return DailyExchangeSpeech.joining([
                exchange.spokenAnswer(partnerName: copy.partnerName),
                exchange.since.spoken(partnerName: copy.partnerName),
                state.showsHidingTip ? String(localized: .dailyPromptCardHideTip) : nil,
            ])
        }
        return DailyExchangeSpeech.joining(
            [String(localized: .dailyChallengeHomeActiveTitle), state.todayPrompt] + spokenProgress
        )
    }

    /// Who has answered, and nothing of what they said.
    private var spokenProgress: [String] {
        if copy.hasUnopenedAnswer { return [String(localized: copy.actionTitle)] }
        guard state.completeFollowUp == .bothAnswered else {
            return [String(localized: .dailyPromptCardWaitingMessage(copy.partnerName))]
        }
        return [
            String(localized: .dailyChallengeHomePartnerAnsweredTitle(copy.partnerName)),
            copy.hasHiddenMessage ? String(localized: .homeUnreadChatsHiddenPreview) : nil,
            state.isOwnAnswerUnsent ? String(localized: .dailyPromptCardYoursNotSentMessage) : nil,
        ].compactMap(\.self)
    }

    /// An opened answer is in the chat, also when its words are hidden here. The chat slides in over Us.
    private func open() {
        if DailyPromptCardCopy.opensChat(state), let reply { reply.openChat() } else { onAnswer() }
    }
}

/// Whose words the note shows. A small avatar says it instead of a name.
nonisolated struct DailyPromptPeople {
    let me: LineAuthor
    let partner: LineAuthor
}

/// The partner's portrait on a folded note, in place of words.
private struct DailyNoteAvatar: View {
    let author: LineAuthor

    @ScaledMetric(relativeTo: .title2) private var size: CGFloat = 28
    @Environment(\.dailyPromptRoom.scale) private var scale

    var body: some View {
        AuthorLineAvatar(author: author, size: (size * scale).rounded())
    }
}
