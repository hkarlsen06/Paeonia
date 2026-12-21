import SwiftUI

extension EnvironmentValues {
    /// True on Home's map layout, where today's question sits on the page
    /// instead of in a card.
    @Entry var dailyPromptIsInline = false
}

/// Today's question as part of Home's page, with no card around it: the envelope
/// beside the title and one line, then the button and the partner's waiting questions. The
/// envelope sits beside the words so the map above keeps its height, and with it room to
/// show both partners north up. At accessibility text sizes the words need the full width,
/// so the envelope goes above them.
///
/// It is one view for both shapes. Once today's question is answered the envelope shrinks,
/// the words blur from the old to the new in place, and the button changes color, instead
/// of one layout fading into another. While the partner has not answered,
/// the row opens this person's answer and has no button. `DailyPromptCard` draws the
/// envelope on `DailyPromptEnvelopeSpot`.
struct DailyPromptInlineCard: View {
    let state: DailyChallengeCardState
    let art: DailyPromptCardArt
    let copy: DailyPromptCardCopy
    let partnerPhotoAssetID: UUID?
    var zoomNamespace: Namespace.ID?
    var onAnswer: () -> Void
    var onOpenPartnerQuestion: (UUID) -> Void

    private static let envelopeWidth: CGFloat = 112
    private static let stackedEnvelopeWidth: CGFloat = 132
    private static let compactEnvelopeWidth: CGFloat = 68

    @Environment(\.homeMapExplorer) private var homeMapExplorer
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isStacked: Bool { dynamicTypeSize >= .xxxLarge }
    private var isCompact: Bool { art.shape == .compact }

    /// The picture card's words sit centered under the envelope at accessibility sizes.
    private var centersWords: Bool { isStacked && !isCompact }

    var body: some View {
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
                partnerPhotoAssetID: partnerPhotoAssetID,
                zoomNamespace: zoomNamespace,
                onOpen: onOpenPartnerQuestion
            )
        }
        .frame(maxWidth: .infinity)
    }

    /// The whole row opens the question. Only the short row waiting for the partner is a
    /// button to VoiceOver, since otherwise the button under it does the same.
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

    /// The short row's envelope is as tall as its two lines. The picture card's words center
    /// on its taller envelope. The chevron centers on the words, not on the room above the
    /// envelope.
    private var envelopeAndWords: some View {
        let layout = isStacked
            ? AnyLayout(VStackLayout(alignment: centersWords ? .center : .leading, spacing: PaeoniaSpacing.space12))
            : isCompact
            ? AnyLayout(EnvelopeSpanningWords(titleCapHeight: titleCapHeight, spacing: PaeoniaSpacing.space16))
            : AnyLayout(HStackLayout(alignment: .center, spacing: PaeoniaSpacing.space16))
        return HStack(alignment: .dailyPromptWords, spacing: PaeoniaSpacing.space16) {
            layout {
                envelope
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

    /// On the short row the envelope sits at the bottom of a square, leaving room above for
    /// the letter to rise. Beside the words, `EnvelopeSpanningWords` sizes it. The picture
    /// card's words center on the envelope itself, not on the room above it.
    private var envelope: some View {
        let width = isCompact ? Self.compactEnvelopeWidth : isStacked ? Self.stackedEnvelopeWidth : Self.envelopeWidth
        let height = width / PaeoniaEnvelopeLayer.aspect
        let sizesItself = !(isCompact && !isStacked)
        return DailyPromptEnvelopeSpot(width: sizesItself ? width : nil, shape: art.shape)
            .frame(
                width: sizesItself ? width : nil,
                height: sizesItself ? (isCompact ? width : height) : nil,
                alignment: .bottom
            )
            .alignmentGuide(VerticalAlignment.center) { dimensions in
                dimensions.height - height / 2
            }
            .accessibilityHidden(true)
    }

    private var words: some View {
        VStack(alignment: centersWords ? .center : .leading, spacing: isCompact ? 0 : PaeoniaSpacing.space4) {
            Text(copy.title)
                .font(titleFont)
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityAddTraits(.isHeader)
                .oneLineBesideEnvelope(isCompact && !isStacked)
                .paeoniaLoadingReveal(copy.isLoading, showsTextPlaceholder: true)
                // Keep the center of the new line at the center of the placeholder.
                .frame(maxWidth: centersWords ? .infinity : nil)
                .changesWords(String(localized: copy.title), reduceMotion: reduceMotion)
            if let message = isCompact ? copy.message : copy.messageOrPlaceholder {
                ZStack(alignment: .top) {
                    Text(verbatim: message)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .oneLineBesideEnvelope(isCompact && !isStacked)
                        .lineLimit(isStacked || isCompact ? nil : 3)
                        .paeoniaLoadingReveal(copy.isLoading, delay: 0.04, showsTextPlaceholder: true)
                        .frame(maxWidth: centersWords ? .infinity : nil)
                        .changesWords(message, reduceMotion: reduceMotion)
                    if copy.isLoading {
                        // Keep the loading height so the card still glides down as it fills.
                        Text(verbatim: message)
                            .lineLimit(isStacked ? 2 : 1, reservesSpace: true)
                            .hidden()
                            .accessibilityHidden(true)
                    }
                }
                .font(isCompact ? .subheadline : PaeoniaTypography.body)
                .accessibilityHidden(copy.isLoading)
            }
        }
        .multilineTextAlignment(centersWords ? .center : .leading)
        .fixedSize(horizontal: false, vertical: true)
        .alignmentGuide(.dailyPromptWords) { $0[VerticalAlignment.center] }
        // The rest of the width, so the lines keep their place in the geometry group while
        // the shorter question replaces the placeholder.
        .frame(maxWidth: .infinity, alignment: centersWords ? .center : .leading)
        .overlay {
            if copy.isLoading {
                Color.clear
                    .accessibilityElement()
                    .accessibilityLabel(Text(.dailyChallengeHomeLoadingTitle))
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }

    private var titleFont: Font {
        isCompact ? PaeoniaTypography.title : PaeoniaTypography.illustratedTitle
    }

    /// The cap height of the short row's title, `PaeoniaTypography.title`, at this text size.
    private var titleCapHeight: CGFloat {
        UIFont.preferredFont(
            forTextStyle: .title2,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        ).capHeight
    }
}

/// The short row beside Home's map: the envelope, then the words. The envelope reaches from
/// the top of the title's capitals down to the last line's baseline, so it grows with the
/// text size. Above it the row keeps a square free for the letter to rise into.
private struct EnvelopeSpanningWords: Layout {
    let titleCapHeight: CGFloat
    let spacing: CGFloat

    private struct Frames {
        var envelope: CGRect
        var words: CGRect
        var wordsMiddle: CGFloat
        var size: CGSize
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = frames(proposal: ProposedViewSize(bounds.size), subviews: subviews)
        for (subview, frame) in zip(subviews, [frames.envelope, frames.words]) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        guard guide == .dailyPromptWords else { return nil }
        return frames(proposal: ProposedViewSize(bounds.size), subviews: subviews).wordsMiddle
    }

    private func frames(proposal: ProposedViewSize, subviews: Subviews) -> Frames {
        let words = subviews[1]
        // The words keep to one line, so their baselines do not depend on their width.
        let lines = words.dimensions(in: ProposedViewSize(width: proposal.width, height: nil))
        let envelopeHeight = lines[.lastTextBaseline] - lines[.firstTextBaseline] + titleCapHeight
        let envelopeWidth = envelopeHeight * PaeoniaEnvelopeLayer.aspect
        let wordsX = envelopeWidth + spacing
        let wordsWidth = proposal.width.map { max($0 - wordsX, 0) } ?? lines.width
        let placed = words.dimensions(in: ProposedViewSize(width: wordsWidth, height: nil))
        let roomAbove = max(envelopeWidth - placed[.lastTextBaseline], 0)
        let wordsFrame = CGRect(x: wordsX, y: roomAbove, width: placed.width, height: placed.height)
        return Frames(
            envelope: CGRect(
                x: 0,
                y: roomAbove + placed[.lastTextBaseline] - envelopeHeight,
                width: envelopeWidth,
                height: envelopeHeight
            ),
            words: wordsFrame,
            wordsMiddle: roomAbove + placed[.dailyPromptWords],
            size: CGSize(width: wordsX + placed.width, height: roomAbove + placed.height)
        )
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

private extension View {
    /// New words blur in where the old ones blur out, instead of the two crossfading on top
    /// of each other.
    func changesWords(_ words: String, reduceMotion: Bool) -> some View {
        let reveal = AnyTransition(BlurReplaceTransition(configuration: .upUp))
        return transition(reduceMotion ? .opacity : reveal).id(words)
    }

    /// Beside the envelope on Home's map the words keep to one line, shrinking a little
    /// before they cut off. At accessibility text sizes they sit under it and wrap.
    @ViewBuilder
    func oneLineBesideEnvelope(_ isBeside: Bool) -> some View {
        if isBeside {
            lineLimit(1).minimumScaleFactor(0.7)
        } else {
            self
        }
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
    /// Nil takes the size its layout offers.
    let width: CGFloat?
    let shape: DailyPromptCardArt.Shape

    var body: some View {
        Color.clear
            .frame(width: width, height: width.map { $0 / PaeoniaEnvelopeLayer.aspect })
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
