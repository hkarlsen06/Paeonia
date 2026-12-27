import SwiftUI

extension EnvironmentValues {
    /// True where today's question sits on the page instead of in a card: in Chats and on
    /// Us, but not beside the map on a wide iPad.
    @Entry var dailyPromptIsInline = false
    @Entry var dailyPromptRoom = DailyPromptRoom()
}

/// Today's question on Us is bigger while the screen has room for it.
nonisolated struct DailyPromptRoom: Equatable {
    var scale: CGFloat = 1
    var width: CGFloat = .infinity

    /// As big as `scale` says, or as fits on one line. Words that need more lines keep their usual size.
    func scale(forLine width: CGFloat) -> CGFloat {
        width > 0 ? max(1, min(scale, self.width / width)) : scale
    }
}

/// Today's question as part of the page on Us and in Chats, with no card around it. While it waits for an answer
/// its title is centered over a pair: the sealed envelope, and the pink note this person writes
/// on. The two are about as tall as each other, lean opposite ways and stand side by side, so the
/// map above keeps its height, and with it room to show both partners north up. Once the question is
/// answered `DailyPromptNote` takes its place, with its title where this one was.
struct DailyPromptInlineCard: View {
    let state: DailyChallengeCardState
    let art: DailyPromptCardArt
    let copy: DailyPromptCardCopy
    let people: DailyPromptPeople
    /// The note has left, and the envelope stands in the middle to open.
    var envelopeIsAlone = false
    /// How far the seal has broken, from 0 to 1, and how far the envelope has opened after it.
    var sealBreak: Double = 0
    var envelopeOpening = DailyPromptEnvelopeOpening.closed
    var noteIsOnItsWay = false
    /// The letter in the open envelope, when the note comes out of it.
    var letter: CGRect?
    var zoomNamespace: Namespace.ID?
    var onAnswer: () -> Void
    var onOpenPartnerQuestion: (UUID) -> Void

    private static let envelopeWidth: CGFloat = 124

    @Environment(\.homeMapExplorer) private var homeMapExplorer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dailyPromptRoom) private var room

    private var isAnswered: Bool { art.shape == .note }

    var body: some View {
        ZStack(alignment: .top) {
            if isAnswered {
                DailyPromptNote(
                    state: state,
                    copy: copy,
                    people: people,
                    isOnItsWay: noteIsOnItsWay,
                    letter: letter,
                    zoomNamespace: zoomNamespace,
                    onAnswer: onAnswer,
                    onOpenPartnerQuestion: onOpenPartnerQuestion
                )
                .transition(letter == nil ? .opacity : .dailyNoteFromEnvelope)
                .zIndex(1)
            } else {
                question
                    // The loading lines leave at once, so they are never under the note's title.
                    .transition(.asymmetric(insertion: .opacity, removal: .dailyQuestion(leavesAtOnce: copy.isLoading)))
            }
        }
        .frame(maxWidth: .infinity)
        // The loading lines are the picture's, so a day that is already done has to reveal itself.
        .transaction(value: copy.isLoading) { transaction in
            guard isAnswered else { return }
            transaction.animation = reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.loadingReveal
        }
    }

    private var question: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            Button(action: onAnswer) {
                titleAndPair
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: spokenWords))
            }
            .buttonStyle(.paeoniaPressableCard)
            .disabled(copy.isLoading)
            .accessibilityIdentifier("home.dailyPrompt.action")
            // It lies on Home's map, so a drag or a pinch on it or beside it moves the map.
            .homeMapRows("question", homeMapExplorer)

            LockedPartnerQuestionRows(
                state: state,
                partnerName: copy.partnerName,
                partnerPhotoAssetID: people.partner.photoAssetID,
                zoomNamespace: zoomNamespace,
                onOpen: onOpenPartnerQuestion
            )
        }
    }

    private var titleAndPair: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            heading
                // The open flap reaches up over it.
                .opacity(envelopeOpening == .closed ? 1 : 0)
            DailyQuestionPairLayout(envelopeIsAlone: envelopeIsAlone) {
                envelope
                note
                    .scaleEffect(envelopeIsAlone ? 0.9 : 1)
                    .opacity(envelopeIsAlone ? 0 : 1)
            }
            .environment(\.dailyPromptRoom.scale, pairScale)
        }
    }

    /// The envelope and the note stay side by side, inside the edges the cards on Us share.
    private var pairScale: CGFloat {
        let words = DailyNoteFont.width(of: String(localized: action), at: dynamicTypeSize)
        let gaps = DailyQuestionPairLayout.gap + PaeoniaSpacing.space4
        return DailyPromptRoom(scale: room.scale, width: room.width - gaps)
            .scale(forLine: Self.envelopeWidth + words + 2 * DailyNoteFont.margin)
    }

    // MARK: Words

    private var heading: some View {
        DailyQuestionHeading(label: label, title: title, detail: failure, isLoading: copy.isLoading)
    }

    private var label: LocalizedStringResource? {
        if failure != nil { return nil }
        return state.hasPartnerAnsweredToday
            ? .dailyChallengeHomePartnerAnsweredTitle(copy.partnerName) : .dailyChallengeHomeActiveTitle
    }

    private var title: String? {
        switch state.kind {
        case .loadFailed: String(localized: copy.title)
        case .complete: state.todayPrompt
        case .loading, .noChallenge, .active: copy.messageOrPlaceholder
        }
    }

    private var failure: String? {
        if case .loadFailed = state.kind { copy.message } else { nil }
    }

    /// The day's answer may be in already, behind the answer flow, so this isn't the state's action.
    private var action: LocalizedStringResource {
        failure == nil ? .dailyChallengeOpenButton : copy.actionTitle
    }

    private var spokenWords: String {
        if copy.isLoading { return String(localized: .dailyChallengeHomeLoadingTitle) }
        return DailyExchangeSpeech.joining(
            [label.map { String(localized: $0) }, title, failure, String(localized: action)]
        )
    }

    // MARK: The pair

    /// The same as the note's once the question is answered.
    private var tilt: Double { DailyNoteTilt.degrees(for: state.todayPrompt ?? "") }

    private var envelope: some View {
        DailyPromptSealedEnvelope(
            width: Self.envelopeWidth * pairScale, seal: art.seal, sealBreak: sealBreak, opening: envelopeOpening
        )
        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 14, y: 8)
        .rotationEffect(.degrees(envelopeIsAlone ? 0 : -tilt))
        // Not part of the loading look, since the day may turn out done and show the note instead.
        .paeoniaLoadingReveal(copy.isLoading)
        .reportsDailyEnvelope()
    }

    private var note: some View {
        DailyNote(paper: failure == nil ? .waiting : .folded, tilt: tilt) {
            DailyNoteWords { Text(action) }
        }
        .paeoniaLoadingReveal(copy.isLoading)
    }
}

/// The envelope and the note side by side in the middle. When the note's words don't fit on one line
/// there, such as with large text, it goes under the envelope.
nonisolated private struct DailyQuestionPairLayout: Layout {
    /// Puts the envelope in the middle. The note keeps its room, so nothing below moves.
    let envelopeIsAlone: Bool

    static let gap = PaeoniaSpacing.space16

    private struct Pair {
        let envelope: CGSize
        let note: CGSize
        let isRow: Bool

        var size: CGSize {
            let gap = DailyQuestionPairLayout.gap
            return isRow
                ? CGSize(width: envelope.width + gap + note.width, height: max(envelope.height, note.height))
                : CGSize(width: max(envelope.width, note.width), height: envelope.height + gap + note.height)
        }
    }

    private func pair(_ subviews: Subviews, in width: CGFloat?) -> Pair {
        let envelope = subviews[0].sizeThatFits(.unspecified)
        let onOneLine = subviews[1].sizeThatFits(.unspecified)
        let isRow = envelope.width + Self.gap + onOneLine.width <= width ?? .infinity
        let note = isRow ? onOneLine : subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return Pair(envelope: envelope, note: note, isRow: isRow)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        return pair(subviews, in: proposal.width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let pair = pair(subviews, in: proposal.width)
        var envelope = CGPoint(x: bounds.midX, y: bounds.minY + pair.envelope.height / 2)
        var note = CGPoint(x: bounds.midX, y: bounds.maxY - pair.note.height / 2)
        if pair.isRow {
            envelope.y = bounds.midY
            if !envelopeIsAlone { envelope.x = bounds.midX - (pair.size.width - pair.envelope.width) / 2 }
            note = CGPoint(x: bounds.midX + (pair.size.width - pair.note.width) / 2, y: bounds.midY)
        }
        subviews[0].place(at: envelope, anchor: .center, proposal: ProposedViewSize(pair.envelope))
        subviews[1].place(at: note, anchor: .center, proposal: ProposedViewSize(width: pair.note.width, height: nil))
    }
}

/// What this is and the question's short title, over the envelope or the note.
struct DailyQuestionHeading: View {
    let label: LocalizedStringResource?
    let title: String?
    var detail: String?
    var isLoading = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dailyPromptRoom) private var room

    var body: some View {
        let scale = room.scale(forLine: title.map {
            DailyNoteFont.width(of: $0, at: dynamicTypeSize, weight: .semibold)
        } ?? 0)
        VStack(spacing: PaeoniaSpacing.space2) {
            if let label {
                Text(label)
                    .font(.subheadline.scaled(by: scale))
                    .contentTransition(.interpolate)
                    .foregroundStyle(.paeoniaTextSecondary)
                    // The quietest line keeps to one, so the largest text has room for the answer.
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .paeoniaLoadingReveal(isLoading, showsTextPlaceholder: true)
                    .changesWords(String(localized: label), reduceMotion: reduceMotion, leavesAtOnce: isLoading)
            }
            if let title {
                // Which question it is. After a long day an answer alone may mean nothing.
                Text(verbatim: title)
                    .font(PaeoniaTypography.illustratedTitle.scaled(by: scale))
                    .contentTransition(.interpolate)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .paeoniaLoadingReveal(isLoading, delay: 0.04, showsTextPlaceholder: true)
                    .changesWords(title, reduceMotion: reduceMotion, leavesAtOnce: isLoading)
            }
            if let detail {
                Text(verbatim: detail)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.center)
    }
}

extension View {
    /// New words blur in where the old ones blur out, instead of the two crossfading on top
    /// of each other. The loading lines leave at once, so they are never under the new words.
    func changesWords(_ words: String, reduceMotion: Bool, leavesAtOnce: Bool = false) -> some View {
        let reveal = reduceMotion ? AnyTransition.opacity
            : AnyTransition(BlurReplaceTransition(configuration: .upUp))
        return transition(.asymmetric(insertion: reveal, removal: leavesAtOnce ? .identity : reveal)).id(words)
    }
}

/// The daily envelope with its wax seal on the tip of the flap, `width` wide. When the
/// seal breaks it lifts, turns and fades.
struct DailyPromptSealedEnvelope: View {
    let width: CGFloat
    let seal: DailyPromptCardArt.Seal
    var sealBreak: Double = 0
    var opening = DailyPromptEnvelopeOpening.closed

    var body: some View {
        let height = width / PaeoniaEnvelopeLayer.aspect
        DailyPromptEnvelope(width: width, opening: opening)
            .overlay {
                Image(seal == .pink ? .homeWaxSealPink : .homeWaxSealLavender)
                    .resizable()
                    .scaledToFit()
                    .frame(width: width * 150 / 560)
                    .scaleEffect(1 + 0.4 * sealBreak)
                    .rotationEffect(.degrees(24 * sealBreak))
                    .offset(y: height * (0.614 - 0.5) - 10 * sealBreak)
                    .offset(x: width * (0.495 - 0.5))
                    .opacity(opening == .closed ? 1 - sealBreak : 0)
                    .accessibilityHidden(true)
            }
            .frame(width: width, height: height)
    }
}
