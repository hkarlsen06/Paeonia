import SwiftUI

extension View {
    /// The shared card edge and pink glow while content waits for this person.
    package func paeoniaCardSurface<S: InsettableShape, Fill: ShapeStyle>(
        in shape: S,
        fill: Fill,
        needsAttention: Bool = false
    ) -> some View {
        background {
            shape
                .fill(fill)
                .shadow(color: needsAttention ? .paeoniaAccentGlow : .clear, radius: 12, y: 4)
        }
        .overlay {
            shape.strokeBorder(
                needsAttention ? Color.paeoniaAccentEdge : .paeoniaBorder,
                lineWidth: needsAttention ? PaeoniaRadius.strokeEmphasis : PaeoniaRadius.strokeHairline
            )
            .allowsHitTesting(false)
        }
    }

    /// The plum tile of `PaeoniaCard` and the drawing widget, in one of its tones.
    package func paeoniaTileSurface(
        _ tone: PaeoniaTileTone = .plain, cornerRadius: CGFloat = PaeoniaRadius.card
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        // The shadow comes from the filled shape, which has the card's outline. A shadow on the
        // whole card renders every card offscreen in each frame of a scroll.
        return clipShape(shape)
            .background {
                shape.fill(
                    LinearGradient(
                        colors: [.paeoniaSurfaceSecondary, .paeoniaBackgroundPrimary],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .shadow(color: tone.shadow, radius: tone == .plain ? 8 : 12, y: 4)
            }
            .overlay {
                shape.strokeBorder(tone.edge, lineWidth: tone.edgeWidth)
                    .allowsHitTesting(false)
            }
    }
}

/// The fill stays plum. Only the edge and shadow change when something is waiting.
package enum PaeoniaTileTone: Equatable {
    /// A thin edge and a soft shadow.
    case plain
    /// A pink edge and glow while content waits for this person.
    case attention
    /// A lavender edge and glow, like the daily card's wax seal, for something the partner
    /// left that opens once this person answers too.
    case partnerWaiting

    package var edge: Color {
        switch self {
        case .plain: .paeoniaBorder
        case .attention: .paeoniaAccentEdge
        case .partnerWaiting: Color.paeoniaPartnerWaiting.paeoniaShade(.strong)
        }
    }

    package var edgeWidth: CGFloat { self == .plain ? PaeoniaRadius.strokeDefault : PaeoniaRadius.strokeEmphasis }

    package var shadow: Color {
        switch self {
        case .plain: Color.paeoniaShadow.paeoniaShade(.soft)
        case .attention: .paeoniaAccentGlow
        case .partnerWaiting: Color.paeoniaPartnerWaiting.paeoniaShade(.soft)
        }
    }
}
