import SwiftUI

/// The daily card's envelope with a slip of paper in its pocket for each sentence. The newest
/// slip is in front, and it falls in from above when the count goes up.
struct WaitingLetterEnvelope: View {
    /// Where the envelope is on its way from open to sealed.
    enum Pose {
        case open
        /// The slips are down in the pocket, still under an open flap.
        case filled
        /// The flap folds over the slips.
        case closing
        case closed
        case sealed
    }

    let width: CGFloat
    let slips: Int
    var pose = Pose.open

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Few enough that the pile still reads as slips of paper. Later ones lie behind it.
    private static let mostRises = 5
    private static let tilts: [Double] = [-3, 4, -5, 2.5, -1.5, 5, -4, 3, -2, 1]

    private var height: CGFloat { width / PaeoniaEnvelopeLayer.aspect }
    private var isOpen: Bool { pose == .open || pose == .filled }

    var body: some View {
        PaeoniaEnvelope(
            width: width, isOpen: isOpen, isFlapBehind: isOpen, isLetterInPocket: true
        ) {
            ZStack {
                ForEach(0..<slips, id: \.self) { index in
                    WaitingLetterSlip(size: Self.slipSize(in: width))
                        // Straight in the pocket, so no corner shows outside the envelope.
                        .rotationEffect(.degrees(pose == .open ? Self.tilt(ofSlip: index) : 0))
                        .offset(x: Self.shift(ofSlip: index, in: width), y: rest(index))
                        .transition(
                            reduceMotion ? .opacity : .asymmetric(
                                insertion: .offset(y: -Self.drop(in: width)), removal: .opacity
                            )
                        )
                }
            }
        }
        .overlay(alignment: .topLeading) {
            Image(.homeWaxSealPink)
                .resizable()
                .scaledToFit()
                .frame(width: width * 0.27)
                .position(x: width * 0.495, y: height * 0.614)
                .scaleEffect(pose == .sealed ? 1 : 1.3)
                .opacity(pose == .sealed ? 1 : 0)
                .accessibilityHidden(true)
        }
        .accessibilityHidden(true)
    }

    private func rest(_ index: Int) -> CGFloat {
        guard pose == .open else { return 0 }
        let behind = min(slips - 1 - index, Self.mostRises)
        return Self.front(in: width) - CGFloat(behind) * height * 0.055
    }

    static func tilt(ofSlip index: Int) -> Double { tilts[max(0, index) % tilts.count] }

    private static func shift(ofSlip index: Int, in width: CGFloat) -> CGFloat {
        width * 0.012 * tilts[(max(0, index) + 3) % tilts.count]
    }

    /// Room for the open flap and the slips above the envelope's own frame.
    static func rise(in width: CGFloat) -> CGFloat { width / PaeoniaEnvelopeLayer.aspect * 0.65 }

    static func slipSize(in width: CGFloat) -> CGSize {
        CGSize(width: width * 0.66, height: width / PaeoniaEnvelopeLayer.aspect * 0.9)
    }

    /// Where the front slip rests, from the envelope's center.
    private static func front(in width: CGFloat) -> CGFloat { -width / PaeoniaEnvelopeLayer.aspect * 0.17 }

    /// How far above its rest a slip starts to fall, clear of the pocket.
    private static func drop(in width: CGFloat) -> CGFloat { width / PaeoniaEnvelopeLayer.aspect * 0.8 }

    /// Where a slip starts to fall, for one that flies here first.
    static func dropPoint(ofSlip index: Int, over envelope: CGRect) -> CGPoint {
        CGPoint(
            x: envelope.midX + shift(ofSlip: index, in: envelope.width),
            y: envelope.midY + front(in: envelope.width) - drop(in: envelope.width)
        )
    }
}

/// A folded sentence. Its words don't show, only that there are some.
struct WaitingLetterSlip: View {
    let size: CGSize

    var body: some View {
        RoundedRectangle(cornerRadius: size.width * 0.05, style: .continuous)
            .fill(Color.paeoniaEnvelopePaper)
            .overlay(alignment: .top) {
                VStack(spacing: size.height * 0.07) {
                    ForEach([0.72, 0.8, 0.5], id: \.self) { share in
                        Capsule()
                            .fill(PaeoniaPalette.pink.paeoniaShade(.medium))
                            .frame(width: size.width * share, height: max(1, size.height * 0.035))
                    }
                }
                .padding(.top, size.height * 0.1)
            }
            .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: size.width * 0.02, y: size.width * 0.01)
            .frame(width: size.width, height: size.height)
    }
}

#if DEBUG
#Preview {
    VStack(spacing: PaeoniaSpacing.space40) {
        ForEach([0, 1, 3, 10], id: \.self) { slips in
            WaitingLetterEnvelope(width: 180, slips: slips)
        }
        WaitingLetterEnvelope(width: 180, slips: 3, pose: .sealed)
    }
    .padding(.top, PaeoniaSpacing.space40 * 2)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.paeoniaBackgroundPrimary)
    .preferredColorScheme(.dark)
}
#endif
