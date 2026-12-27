import SwiftUI

/// The slip of pink paper on Us that the partner's answer to today's question lies on. It is as
/// large as what stands on it and lies a little askew.
struct DailyNote<Content: View, Sticker: View>: View {
    let paper: DailyNotePaper.Look
    /// Degrees, clockwise.
    let tilt: Double
    /// What touch and hold on the paper does.
    var hold: DailyNoteHold?
    @ViewBuilder let content: Content
    /// Stuck on the lower trailing corner.
    @ViewBuilder let sticker: Sticker

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dailyPromptRoom.scale) private var scale

    private var sideMargin: CGFloat {
        (dynamicTypeSize.isAccessibilitySize ? PaeoniaSpacing.space16 : DailyNoteFont.margin) * scale
    }

    var body: some View {
        DailyNoteLayout(tilt: tilt) {
            content
                .padding(.horizontal, sideMargin)
                .padding(.vertical, PaeoniaSpacing.space16 * scale)
                .background { DailyNotePaper(look: paper, lowersTrailingCorner: tilt > 0) }
                .rotationEffect(.degrees(tilt))
                .dailyNoteHold(hold, tilt: tilt)
            sticker
        }
    }
}

extension DailyNote where Sticker == EmptyView {
    init(
        paper: DailyNotePaper.Look, tilt: Double, hold: DailyNoteHold? = nil, @ViewBuilder content: () -> Content
    ) {
        self.init(paper: paper, tilt: tilt, hold: hold, content: content) { EmptyView() }
    }
}

/// The note's paper, or the place where it will lie.
struct DailyNotePaper: View {
    enum Look: Equatable {
        /// Only an outline: nobody has written on it yet.
        case outline
        /// Folded over what is written on it.
        case folded
        /// Folded, and it waits for this person, so it has the pink edge of what a tab badge counts.
        case waiting
        case open
    }

    nonisolated static let cornerRadius = PaeoniaRadius.radius8
    /// How far the half behind shows under the one in front.
    private static let fold: CGFloat = 5

    let look: Look
    /// The half behind sticks out most at the corner that lies lowest.
    let lowersTrailingCorner: Bool

    @Environment(\.colorSchemeContrast) private var contrast

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
    }

    var body: some View {
        switch look {
        case .outline:
            shape
                .fill(Color.paeoniaPaper.paeoniaShade(.faint))
                .overlay {
                    shape.strokeBorder(
                        Color.paeoniaPaper.paeoniaShade(contrast == .increased ? .dense : .medium),
                        style: StrokeStyle(lineWidth: PaeoniaRadius.strokeEmphasis, dash: [5, 4])
                    )
                }
        case .open:
            sheet.background { shape.fill(.paeoniaPaper).shadow(color: shadow, radius: 8, y: 4) }
        case .folded, .waiting:
            sheet
                .overlay {
                    // Light on the fold.
                    LinearGradient(
                        colors: [Color.paeoniaTextPrimary.paeoniaShade(.medium), .paeoniaTextPrimary.opacity(0)],
                        startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.16)
                    )
                    .clipShape(shape)
                }
                .overlay {
                    if look == .waiting {
                        shape.strokeBorder(Color.paeoniaAccentPrimary, lineWidth: PaeoniaRadius.strokeEmphasis)
                    }
                }
                .background { shape.fill(.paeoniaPaper).shadow(color: shadowOnPaper, radius: 1.5, y: 1) }
                .padding(.bottom, Self.fold)
                .background {
                    DailyNoteBackHalf(lowersTrailingCorner: lowersTrailingCorner)
                        .fill(Color.paeoniaPaper.mix(with: .paeoniaOrnament, by: 0.7))
                        .shadow(
                            color: look == .waiting ? .paeoniaAccentEdge : shadow,
                            radius: look == .waiting ? 12 : 8, y: 4
                        )
                }
        }
    }

    private var shadow: Color { .paeoniaShadow.paeoniaShade(.medium) }
    private var shadowOnPaper: Color { .paeoniaShadow.paeoniaShade(.soft) }

    /// The paper's grain. A picture, because it lies still while Us scrolls. Its smallest marks are
    /// wider than a pixel, so they stay even when the paper is turned.
    private var sheet: some View {
        Image(.homeNoteGrain)
            .resizable(resizingMode: .tile)
            .accessibilityHidden(true)
            .clipShape(shape)
    }
}

/// The half of a folded note that lies behind. No one folds a note quite straight, so its lower edge
/// runs askew under the front.
nonisolated private struct DailyNoteBackHalf: Shape {
    let lowersTrailingCorner: Bool

    func path(in rect: CGRect) -> Path {
        let askew: CGFloat = 4
        let radius = DailyNotePaper.cornerRadius
        let bottomLeft = CGPoint(x: rect.minX, y: rect.maxY - (lowersTrailingCorner ? askew : 0))
        let bottomRight = CGPoint(x: rect.maxX, y: rect.maxY - (lowersTrailingCorner ? 0 : askew))
        let topLeft = CGPoint(x: rect.minX, y: rect.minY)
        let topRight = CGPoint(x: rect.maxX, y: rect.minY)
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addArc(tangent1End: topRight, tangent2End: bottomRight, radius: radius)
        path.addArc(tangent1End: bottomRight, tangent2End: bottomLeft, radius: radius)
        path.addArc(tangent1End: bottomLeft, tangent2End: topLeft, radius: radius)
        path.addArc(tangent1End: topLeft, tangent2End: topRight, radius: radius)
        path.closeSubpath()
        return path
    }
}

/// Takes the room the turned note takes, so the space to what is over and under it runs from its
/// highest and its lowest corner. `rotationEffect` alone changes no layout.
nonisolated private struct DailyNoteLayout: Layout {
    let tilt: Double

    private var turn: (sin: CGFloat, cos: CGFloat) {
        let radians = tilt * .pi / 180
        return (CGFloat(sin(radians)), CGFloat(cos(radians)))
    }

    /// The turned paper. Its corners are round, so it reaches a little less far than a sharp one.
    private func turned(_ size: CGSize) -> CGSize {
        let round = 2 * DailyNotePaper.cornerRadius
        let width = max(0, size.width - round), height = max(0, size.height - round)
        return CGSize(
            width: width * turn.cos + height * abs(turn.sin) + round,
            height: height * turn.cos + width * abs(turn.sin) + round
        )
    }

    /// What to offer the note, so that it still fits once it is turned.
    private func offer(_ proposal: ProposedViewSize, _ note: LayoutSubview) -> ProposedViewSize {
        let whole = ProposedViewSize(width: proposal.width, height: nil)
        guard let width = proposal.width, width.isFinite else { return whole }
        let excess = turned(note.sizeThatFits(whole)).width - width
        return excess > 0 ? ProposedViewSize(width: width - excess, height: nil) : whole
    }

    /// The middle of the sticker, from the middle of the note.
    private func stickerOffset(on note: CGSize) -> CGPoint {
        let corner = CGPoint(x: note.width / 2 - PaeoniaSpacing.space4, y: note.height / 2 - PaeoniaSpacing.space12)
        return CGPoint(x: corner.x * turn.cos - corner.y * turn.sin, y: corner.x * turn.sin + corner.y * turn.cos)
    }

    /// How far a sticker reaches below the note.
    private func overhang(_ subviews: Subviews, note: CGSize) -> CGFloat {
        guard subviews.count > 1 else { return 0 }
        let sticker = subviews[1].sizeThatFits(.unspecified)
        return max(0, stickerOffset(on: note).y + sticker.height / 2 - turned(note).height / 2)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let paper = subviews.first else { return .zero }
        let note = paper.sizeThatFits(offer(proposal, paper))
        let size = turned(note)
        return CGSize(width: size.width, height: size.height + overhang(subviews, note: note))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let paper = subviews.first else { return }
        let offer = offer(proposal, paper)
        let note = paper.sizeThatFits(offer)
        let middle = CGPoint(x: bounds.midX, y: bounds.minY + turned(note).height / 2)
        paper.place(at: middle, anchor: .center, proposal: offer)
        guard subviews.count > 1 else { return }
        let offset = stickerOffset(on: note)
        subviews[1].place(
            at: CGPoint(x: middle.x + offset.x, y: middle.y + offset.y), anchor: .center, proposal: .unspecified
        )
    }
}

/// Text that takes no more room than its longest line. Lines that wrap get about the same length, so
/// no word is left alone, and text past `maxLines` ends in dots.
nonisolated struct DailyNoteTextLayout: Layout {
    let maxWidth: CGFloat
    let maxLines: Int
    let lineHeight: CGFloat
    /// The longest word that must not break.
    let widestWord: CGFloat

    struct Fit {
        var limit: CGFloat?
        var proposal = ProposedViewSize.unspecified
    }

    func makeCache(subviews: Subviews) -> Fit { Fit() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Fit) -> CGSize {
        guard let text = subviews.first else { return .zero }
        return text.sizeThatFits(fit(proposal, text, &cache))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Fit) {
        guard let text = subviews.first else { return }
        text.place(
            at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
            proposal: fit(ProposedViewSize(width: proposal.width, height: nil), text, &cache)
        )
    }

    private func fit(_ proposal: ProposedViewSize, _ text: LayoutSubview, _ cache: inout Fit) -> ProposedViewSize {
        let limit = min(proposal.width ?? maxWidth, maxWidth)
        if cache.limit != limit {
            cache = Fit(limit: limit, proposal: fit(limit, text))
        }
        return cache.proposal
    }

    private func fit(_ limit: CGFloat, _ text: LayoutSubview) -> ProposedViewSize {
        let whole = text.sizeThatFits(ProposedViewSize(width: limit, height: nil))
        let tallest = (CGFloat(maxLines) + 0.5) * lineHeight
        guard whole.height <= tallest else { return ProposedViewSize(width: limit, height: tallest) }
        let width = fittingWidth(for: whole) { candidate in
            let size = text.sizeThatFits(ProposedViewSize(width: candidate, height: nil))
            return size.height
        }
        return ProposedViewSize(width: width, height: whole.height)
    }

    /// The narrowest width that keeps the number of lines.
    func fittingWidth(for whole: CGSize, heightAt: (CGFloat) -> CGFloat) -> CGFloat {
        var fits = whole.width.rounded(.up)
        // The avatar adds a fraction of a point. Both bounds must be whole points
        // or the rounded midpoint can keep landing on the same upper bound.
        var tooNarrow = min(widestWord.rounded(.up), fits) - 1
        while whole.height > 1.5 * lineHeight, fits - tooNarrow > 1 {
            let width = ((fits + tooNarrow) / 2).rounded(.up)
            if heightAt(width) <= whole.height + 0.5 {
                fits = width
            } else {
                tooNarrow = width
            }
        }
        return fits
    }
}

nonisolated enum DailyNoteTilt {
    /// Between 1 and 2.5 degrees to either side. The same words always lie the same way, also
    /// after a restart, which `Hasher` would not promise.
    static func degrees(for words: String) -> Double {
        // FNV-1a, then a mix, because its high bits hardly differ between short texts.
        var hash = words.utf8.reduce(UInt64(0xCBF2_9CE4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01B3 }
        hash = (hash ^ (hash >> 33)) &* 0xFF51_AFD7_ED55_8CCD
        hash ^= hash >> 33
        let degrees = 1 + 1.5 * Double(hash >> 1 & 0xFFFF) / Double(0xFFFF)
        return hash & 1 == 0 ? degrees : -degrees
    }
}
