import SwiftUI

/// The sheet of paper a sentence is written on, in the envelope's own white. The beginning and
/// the words after it are one text in one font.
struct WaitingLetterPaper<Words: View>: View {
    let beginning: String?
    /// A tap on the paper beside the words, which sit in front and take their own taps.
    var onTap: () -> Void = {}
    @ViewBuilder let words: Words

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let beginning {
                Text(verbatim: beginning)
                    .fixedSize(horizontal: false, vertical: true)
                    // The field's label says it.
                    .accessibilityHidden(true)
            }
            words
        }
        .font(.system(.title3, design: .serif))
        .foregroundStyle(.paeoniaTextInverse)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .padding(PaeoniaSpacing.space20)
        .background {
            RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
                .fill(Color.paeoniaEnvelopePaper)
                .onTapGesture(perform: onTap)
                .accessibilityHidden(true)
        }
    }
}

/// A finished sentence on its way into the envelope. The lower half folds up over the words, and
/// the folded sheet flies to where the slip falls in.
struct WaitingLetterFlight: Equatable {
    let beginning: String?
    let words: String
    let paper: CGRect
    let envelope: CGRect
    /// Its place among the slips, which decides how it tilts.
    let slip: Int
}

struct WaitingLetterFlyingPaper: View, Animatable {
    let flight: WaitingLetterFlight
    /// 0 flat, 1 folded in half.
    var fold: Double
    /// 0 where it was written, 1 over the envelope.
    var travel: Double

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(fold, travel) }
        set { (fold, travel) = (newValue.first, newValue.second) }
    }

    var body: some View {
        let paper = flight.paper.size
        let slip = WaitingLetterEnvelope.slipSize(in: flight.envelope.width)
        let end = WaitingLetterEnvelope.dropPoint(ofSlip: flight.slip, over: flight.envelope)
        // Folded, only the upper half is left.
        let start = CGPoint(x: flight.paper.midX, y: flight.paper.midY - paper.height / 4 * fold)
        ZStack {
            half(.top)
            half(.bottom)
                .overlay { back.opacity(fold > 0.5 ? 1 : 0) }
                .rotation3DEffect(.degrees(178 * fold), axis: (x: 1, y: 0, z: 0), perspective: 0.2)
        }
        // One shadow for the whole sheet, so no crease shows before it folds.
        .compositingGroup()
        .frame(width: paper.width, height: paper.height)
        .offset(y: paper.height / 4 * fold)
        // On the way down the sheet becomes the slip that falls in from here.
        .overlay {
            WaitingLetterSlip(size: CGSize(width: paper.width, height: paper.height / 2))
                .opacity(min(1, travel * 1.6))
        }
        .scaleEffect(
            x: 1 + (slip.width / paper.width - 1) * travel,
            y: 1 + (slip.height / (paper.height / 2) - 1) * travel
        )
        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 6, y: 3)
        .rotationEffect(.degrees(WaitingLetterEnvelope.tilt(ofSlip: flight.slip) * travel))
        .position(x: start.x + (end.x - start.x) * travel, y: start.y + (end.y - start.y) * travel)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func half(_ edge: VerticalEdge) -> some View {
        WaitingLetterPaper(beginning: flight.beginning) {
            Text(verbatim: flight.words)
        }
        .frame(width: flight.paper.width, height: flight.paper.height, alignment: .top)
        .mask(alignment: edge == .top ? .top : .bottom) {
            Rectangle().frame(height: flight.paper.height / 2)
        }
    }

    private var back: some View {
        RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
            .fill(Color.paeoniaEnvelopePaper)
            .mask(alignment: .bottom) { Rectangle().frame(height: flight.paper.height / 2) }
    }
}
