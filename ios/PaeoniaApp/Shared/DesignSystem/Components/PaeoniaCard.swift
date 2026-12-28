import SwiftUI

package struct PaeoniaCard<Content: View>: View {
    package enum Surface {
        /// The plum tile with a thin edge and a soft shadow, the same as the drawing widget's
        /// (`paeoniaTileSurface`).
        case tile
        /// The tile with a pink edge and glow, for something that waits for this person and
        /// counts toward a tab's badge (`PaeoniaTileTone.attention`).
        case attention
        /// The tile in lavender, for something the partner left that opens once this person
        /// answers too (`PaeoniaTileTone.partnerWaiting`).
        case partnerWaiting
        /// The raised plum fill of `PaeoniaGroupedList` rows, for cards on settings screens
        /// that sit beside those lists.
        case raised
    }

    private let content: Content
    private let padding: CGFloat
    private let surface: Surface
    private let cornerRadius: CGFloat

    package init(
        padding: CGFloat = PaeoniaSpacing.cardContentPadding,
        surface: Surface = .tile,
        cornerRadius: CGFloat = PaeoniaRadius.card,
        @ViewBuilder content: () -> Content
    ) {
        self.content = content()
        self.padding = padding
        self.surface = surface
        self.cornerRadius = cornerRadius
    }

    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let padded = content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)

        if surface == .raised {
            padded
                .clipShape(shape)
                .paeoniaCardSurface(in: shape, fill: Color.paeoniaSurfacePrimary)
        } else {
            padded.paeoniaTileSurface(tone, cornerRadius: cornerRadius)
        }
    }

    private var tone: PaeoniaTileTone {
        switch surface {
        case .attention: .attention
        case .partnerWaiting: .partnerWaiting
        case .tile, .raised: .plain
        }
    }
}
