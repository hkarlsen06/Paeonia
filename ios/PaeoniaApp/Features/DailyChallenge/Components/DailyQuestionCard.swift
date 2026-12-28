import SwiftUI

/// A question set on a raised card with a soft petal glow.
///
/// The card hugs its content. When there is too little room, the question
/// shrinks a little to fit instead of being cut off.
struct DailyQuestionCard<Header: View, Footer: View>: View {
    let prompt: String
    private let cornerRadius: CGFloat
    private let header: Header
    private let footer: Footer

    init(
        prompt: String,
        cornerRadius: CGFloat = PaeoniaRadius.card,
        @ViewBuilder header: () -> Header,
        @ViewBuilder footer: () -> Footer
    ) {
        self.prompt = prompt
        self.cornerRadius = cornerRadius
        self.header = header()
        self.footer = footer()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
            header

            Text(prompt)
                .font(PaeoniaTypography.heroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .minimumScaleFactor(0.5)
                // When the question does change size, its lines rewrap. Animated, the
                // words fly between the two layouts, so the new size takes over at once
                // while the card resizes.
                .contentTransition(.identity)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .layoutPriority(1)

            footer
        }
        .padding(PaeoniaSpacing.space24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { cardBackground }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeHairline)
        }
    }

    /// A raised plum gradient, a petal glow from the top corner, and a large faint
    /// tilted question mark in the empty top-right corner.
    private var cardBackground: some View {
        ZStack(alignment: .topTrailing) {
            LinearGradient(
                colors: [.paeoniaSurfacePrimary, .paeoniaSurfaceSecondary],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RadialGradient(
                colors: [PaeoniaPalette.petalLight.paeoniaShade(.soft), .clear],
                center: .topLeading,
                startRadius: 0,
                endRadius: 320
            )

            Text(verbatim: "?")
                .font(.system(size: 160, weight: .bold, design: .serif))
                .foregroundStyle(PaeoniaPalette.petalLight.paeoniaShade(.faint))
                .rotationEffect(.degrees(12))
                .padding(.top, -PaeoniaSpacing.space8)
                .padding(.trailing, PaeoniaSpacing.space24)
        }
        .accessibilityHidden(true)
    }
}

extension DailyQuestionCard where Footer == EmptyView {
    init(prompt: String, @ViewBuilder header: () -> Header) {
        self.init(prompt: prompt, header: header, footer: { EmptyView() })
    }
}

#if DEBUG
#Preview {
    VStack(spacing: PaeoniaSpacing.space16) {
        DailyQuestionCard(
            prompt: "In a short voice note, what sound, place or moment from today is hard to put into words?"
        ) {
            EmptyView()
        } footer: {
            EmptyView()
        }

        DailyQuestionCard(prompt: "What made you smile today?") {
            Text(.homeDailyPromptEyebrow)
                .paeoniaEyebrowStyle()
        }
    }
    .padding()
    .background(PaeoniaGlowBackground())
    .preferredColorScheme(.dark)
}
#endif
