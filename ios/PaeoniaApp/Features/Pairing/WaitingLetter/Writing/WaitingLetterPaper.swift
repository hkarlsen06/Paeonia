import SwiftUI

/// The sheet a sentence is written on, in the envelope's own white. The faint crease is where it
/// folds on its way into the envelope.
struct WaitingLetterPaper: View {
    var body: some View {
        Color.paeoniaEnvelopePaper
            .overlay { crease }
            .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius8, style: .continuous))
            .accessibilityHidden(true)
    }

    private var crease: some View {
        VStack(spacing: 0) {
            Color.clear.overlay(alignment: .bottom) {
                LinearGradient(
                    colors: [.clear, .paeoniaTextInverse.paeoniaShade(.faint)], startPoint: .top, endPoint: .bottom
                )
                .frame(height: PaeoniaSpacing.space16)
            }
            Color.clear.overlay(alignment: .top) {
                Color.white.frame(height: PaeoniaRadius.strokeDefault)
            }
        }
    }
}

/// A finished sentence on its way into the envelope. The lower half folds up over the words, and
/// the folded sheet flies to where the slip falls in.
struct WaitingLetterFlight: Equatable {
    let sentence: UIImage?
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
        let size = CGSize(
            width: paper.width + (slip.width - paper.width) * travel,
            height: paper.height / 2 + (slip.height - paper.height / 2) * travel
        )
        ZStack {
            half(.top)
            half(.bottom)
                .overlay { back.opacity(fold > 0.5 ? 1 : 0) }
                .rotation3DEffect(.degrees(178 * fold), axis: (x: 1, y: 0, z: 0), perspective: 0.2)
        }
        // One shadow for the whole sheet, so it is one paper until it folds.
        .compositingGroup()
        .frame(width: paper.width, height: paper.height)
        .offset(y: paper.height / 4 * fold)
        .scaleEffect(x: size.width / paper.width, y: size.height / (paper.height / 2))
        // On the way down the sheet becomes the slip that falls in from here.
        .overlay {
            PaeoniaEnvelopeLetter(width: size.width, height: size.height)
                .opacity(min(1, travel * 1.6))
        }
        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 6, y: 3)
        .rotationEffect(.degrees(WaitingLetterEnvelope.tilt(ofSlip: flight.slip) * travel))
        .position(x: start.x + (end.x - start.x) * travel, y: start.y + (end.y - start.y) * travel)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func half(_ edge: VerticalEdge) -> some View {
        WaitingLetterPaper()
            .overlay(alignment: .topLeading) {
                if let sentence = flight.sentence { Image(uiImage: sentence).accessibilityHidden(true) }
            }
            .mask(alignment: edge == .top ? .top : .bottom) {
                Rectangle().frame(height: flight.paper.height / 2)
            }
    }

    private var back: some View {
        RoundedRectangle(cornerRadius: PaeoniaRadius.radius8, style: .continuous)
            .fill(Color.paeoniaEnvelopePaper)
            .mask(alignment: .bottom) { Rectangle().frame(height: flight.paper.height / 2) }
    }
}
