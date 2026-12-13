import SwiftUI

/// A small folded paper, 72 by 288 pt, for the waiting screen. It shows how far
/// the figure has come. Done parts are paper backs, the part being drawn has a
/// slow shimmer, and the parts after it are empty dashed outlines. It is only a
/// picture, so VoiceOver skips it. The title above says the same in words.
struct ExquisiteCorpseMiniFold: View {
    static let size = CGSize(width: 72, height: 288)

    let partsDone: Int
    /// The part being drawn right now. Nil when nobody is drawing.
    let openPart: ExquisiteCorpsePartKind?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<Self.partCount, id: \.self) { index in
                panel(index)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityHidden(true)
    }

    private enum PanelState {
        case done
        case open
        case waiting
    }

    private func state(of index: Int) -> PanelState {
        if index < partsDone {
            .done
        } else if index == openPart?.rawValue {
            .open
        } else {
            .waiting
        }
    }

    @ViewBuilder
    private func panel(_ index: Int) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: index == 0 ? Self.corner : 0,
            bottomLeadingRadius: index == Self.partCount - 1 ? Self.corner : 0,
            bottomTrailingRadius: index == Self.partCount - 1 ? Self.corner : 0,
            topTrailingRadius: index == 0 ? Self.corner : 0,
            style: .continuous
        )
        switch state(of: index) {
        case .done:
            ExquisiteCorpsePaperBack()
                .clipShape(shape)
        case .open:
            ExquisiteCorpsePaperBack()
                .overlay { ExquisiteCorpseShimmer() }
                .clipShape(shape)
        case .waiting:
            // Inset, so two outlines in a row never share an edge.
            shape
                .inset(by: PaeoniaSpacing.space2)
                .strokeBorder(
                    .paeoniaTextTertiary,
                    style: StrokeStyle(lineWidth: PaeoniaRadius.strokeDefault, dash: [4, 3])
                )
        }
    }

    private static let partCount = ExquisiteCorpsePartKind.allCases.count
    private static let corner = PaeoniaRadius.radius12
}

/// The waiting page and the loading reveal share the same moving light.
/// Keep the tinted paper when motion is off.
struct ExquisiteCorpseShimmer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Color.paeoniaAccentWell
            .overlay {
                if !reduceMotion, scenePhase == .active { Band() }
            }
            .clipped()
            .accessibilityHidden(true)
    }

    private struct Band: View {
        @State private var isSweeping = false

        var body: some View {
            GeometryReader { proxy in
                let width = proxy.size.width
                let band = width * 0.6
                LinearGradient(
                    colors: [.clear, .paeoniaTextPrimary.paeoniaShade(.soft), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: band)
                .animation(PaeoniaMotion.standardCurve(duration: 2.4).repeatForever(autoreverses: false)) {
                    $0.offset(x: isSweeping ? width : -band)
                }
            }
            .onAppear { isSweeping = true }
        }
    }
}

#if DEBUG
#Preview {
    HStack(alignment: .top, spacing: PaeoniaSpacing.space24) {
        ExquisiteCorpseMiniFold(partsDone: 0, openPart: .head)
        ExquisiteCorpseMiniFold(partsDone: 1, openPart: .body)
        ExquisiteCorpseMiniFold(partsDone: 2, openPart: .legs)
        ExquisiteCorpseMiniFold(partsDone: 3, openPart: .feet)
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.paeoniaBackgroundSecondary)
    .preferredColorScheme(.dark)
}
#endif
