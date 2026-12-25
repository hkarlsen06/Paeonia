import SwiftUI

extension EnvironmentValues {
    /// True on Home's map layout, where today's question sits on the page
    /// instead of in a card.
    @Entry var dailyPromptIsInline = false
}

/// Today's question as part of Home's page. While it waits for an answer it has no card around
/// it: the envelope beside the title and one line, then the button and the partner's waiting
/// questions. The envelope sits beside the words so the map above keeps its height, and with it
/// room to show both partners north up. At accessibility text sizes the words need the full width,
/// so the envelope goes above them. Once the question is answered `DailyPromptCompactCard` takes
/// its place and the envelope shrinks into it. `DailyPromptCard` draws the envelope on
/// `DailyPromptEnvelopeSpot`.
struct DailyPromptInlineCard: View {
    let state: DailyChallengeCardState
    let art: DailyPromptCardArt
    let copy: DailyPromptCardCopy
    let people: DailyPromptPeople
    var zoomNamespace: Namespace.ID?
    var onAnswer: () -> Void
    var onOpenPartnerQuestion: (UUID) -> Void

    private static let envelopeWidth: CGFloat = 112
    private static let stackedEnvelopeWidth: CGFloat = 132

    @Environment(\.homeMapExplorer) private var homeMapExplorer
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isStacked: Bool { dynamicTypeSize >= .xxxLarge }
    private var isCompact: Bool { art.shape == .compact }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if isCompact {
                DailyPromptCompactCard(
                    state: state,
                    copy: copy,
                    people: people,
                    zoomNamespace: zoomNamespace,
                    onAnswer: onAnswer,
                    onOpenPartnerQuestion: onOpenPartnerQuestion
                )
                .transition(.opacity)
            } else {
                question
                    // The loading lines leave at once, so they are never under the card's words.
                    .transition(.asymmetric(insertion: .opacity, removal: copy.isLoading ? .identity : .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        // The loading lines are the picture's, so a day that is already done has to reveal itself.
        .transaction(value: copy.isLoading) { transaction in
            guard isCompact else { return }
            transaction.animation = reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.loadingReveal
        }
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
            headline
                // No wider than the calendar and the drawing under them. The button and the
                // rows below keep the full width.
                .narrowsToHomeTiles()
                // The row lies on Home's map, so a drag or a pinch on it or beside it moves
                // the map. A tap still opens the question.
                .homeMapRows("question", homeMapExplorer)

            if !copy.waitsForPartner {
                Button(action: onAnswer) {
                    // A container that stays, so only the words change and not the button.
                    ZStack {
                        Text(copy.actionTitle)
                            .paeoniaLoadingReveal(copy.isLoading, delay: 0.08, showsTextPlaceholder: true)
                            .changesWords(String(localized: copy.actionTitle), reduceMotion: reduceMotion)
                    }
                }
                .buttonStyle(PaeoniaProminenceButtonStyle(isProminent: !copy.isReviewAction))
                .disabled(copy.isLoading)
                .accessibilityHidden(copy.isLoading)
                .accessibilityIdentifier("home.dailyPrompt.action")
            }

            LockedPartnerQuestionRows(
                state: state,
                partnerName: copy.partnerName,
                partnerPhotoAssetID: people.partner.photoAssetID,
                zoomNamespace: zoomNamespace,
                onOpen: onOpenPartnerQuestion
            )
        }
        .frame(maxWidth: .infinity)
    }

    /// The whole row opens the question. Only a row without a button under it is a button to
    /// VoiceOver, since otherwise the button does the same.
    private var headline: some View {
        Button(action: onAnswer) {
            envelopeAndWords
                .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableCard)
        .disabled(copy.isLoading)
        .accessibilityRemoveTraits(copy.waitsForPartner ? [] : .isButton)
        .accessibilityHint(copy.waitsForPartner ? Text(copy.actionTitle) : Text(verbatim: ""))
        .accessibilityIdentifier(copy.waitsForPartner ? "home.dailyPrompt.action" : "home.dailyPrompt.question")
    }

    /// The words center on the envelope, and the chevron centers on the words.
    private var envelopeAndWords: some View {
        let layout = isStacked
            ? AnyLayout(VStackLayout(alignment: .center, spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: PaeoniaSpacing.space16))
        return HStack(alignment: .dailyPromptWords, spacing: PaeoniaSpacing.space16) {
            layout {
                DailyPromptEnvelopeSpot(
                    width: isStacked ? Self.stackedEnvelopeWidth : Self.envelopeWidth, shape: .hero
                )
                .accessibilityHidden(true)
                words
            }
            if copy.waitsForPartner && !isStacked {
                Image(systemName: "chevron.right")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextTertiary)
                    .accessibilityHidden(true)
            }
        }
    }

    private var words: some View {
        VStack(alignment: isStacked ? .center : .leading, spacing: PaeoniaSpacing.space4) {
            titleAndMessage
        }
        .multilineTextAlignment(isStacked ? .center : .leading)
        .fixedSize(horizontal: false, vertical: true)
        .alignmentGuide(.dailyPromptWords) { $0[VerticalAlignment.center] }
        // The rest of the width, so the lines keep their place in the geometry group while
        // the shorter question replaces the placeholder.
        .frame(maxWidth: .infinity, alignment: isStacked ? .center : .leading)
        .overlay {
            if copy.isLoading {
                Color.clear
                    .accessibilityElement()
                    .accessibilityLabel(Text(.dailyChallengeHomeLoadingTitle))
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }

    @ViewBuilder
    private var titleAndMessage: some View {
        Text(copy.title)
            .font(PaeoniaTypography.illustratedTitle)
            .foregroundStyle(.paeoniaTextPrimary)
            .accessibilityAddTraits(.isHeader)
            .paeoniaLoadingReveal(copy.isLoading, showsTextPlaceholder: true)
            // Keep the center of the new line at the center of the placeholder.
            .frame(maxWidth: isStacked ? .infinity : nil)
            .changesWords(String(localized: copy.title), reduceMotion: reduceMotion, leavesAtOnce: copy.isLoading)
        let message = copy.messageOrPlaceholder
        ZStack(alignment: .top) {
            Text(verbatim: message)
                .foregroundStyle(.paeoniaTextSecondary)
                .lineLimit(isStacked ? nil : 3)
                .paeoniaLoadingReveal(copy.isLoading, delay: 0.04, showsTextPlaceholder: true)
                .frame(maxWidth: isStacked ? .infinity : nil)
                .changesWords(message, reduceMotion: reduceMotion, leavesAtOnce: copy.isLoading)
            if copy.isLoading {
                // Reserve the message line before the question arrives.
                Text(verbatim: message)
                    .lineLimit(isStacked ? 2 : 1, reservesSpace: true)
                    .hidden()
                    .accessibilityHidden(true)
            }
        }
        .font(PaeoniaTypography.body)
        .accessibilityHidden(copy.isLoading)
    }
}

private extension VerticalAlignment {
    /// The middle of the words beside the envelope.
    nonisolated enum DailyPromptWords: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[VerticalAlignment.center]
        }
    }

    nonisolated static let dailyPromptWords = VerticalAlignment(DailyPromptWords.self)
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

/// Where a shape of the daily card puts its envelope, `width` wide. The spot is empty.
/// `DailyPromptCard` draws one envelope that follows the spot of the shape it shows, so
/// when the card changes shape the same envelope moves and shrinks or grows into its new
/// place instead of one envelope fading out while another fades in.
struct DailyPromptEnvelopeSpot: View {
    let width: CGFloat
    let shape: DailyPromptCardArt.Shape

    var body: some View {
        Color.clear
            .frame(width: width, height: width / PaeoniaEnvelopeLayer.aspect)
            .contentShape(Rectangle())
            .anchorPreference(key: DailyPromptEnvelopeSpots.self, value: .bounds) { [shape: $0] }
    }
}

/// Each shape's envelope spot in the layout pass that placed it. The card reads them in that same
/// pass, so its envelope is drawn on a spot or not at all.
struct DailyPromptEnvelopeSpots: PreferenceKey {
    static var defaultValue: [DailyPromptCardArt.Shape: Anchor<CGRect>] { [:] }

    static func reduce(
        value: inout [DailyPromptCardArt.Shape: Anchor<CGRect>],
        nextValue: () -> [DailyPromptCardArt.Shape: Anchor<CGRect>]
    ) {
        value.merge(nextValue()) { $1 }
    }
}
