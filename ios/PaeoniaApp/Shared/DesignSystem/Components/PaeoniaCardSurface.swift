import SwiftUI

extension View {
    /// The shared card edge and pink glow while content waits for this person.
    func paeoniaCardSurface<S: InsettableShape, Fill: ShapeStyle>(
        in shape: S,
        fill: Fill,
        needsAttention: Bool = false
    ) -> some View {
        background {
            shape
                .fill(fill)
                .shadow(color: needsAttention ? .paeoniaAccentGlow : .clear, radius: 18, y: 6)
        }
        .overlay {
            shape.strokeBorder(
                needsAttention ? Color.paeoniaAccentEdge : .paeoniaBorder,
                lineWidth: needsAttention ? PaeoniaRadius.strokeEmphasis : PaeoniaRadius.strokeHairline
            )
        }
    }

    /// The plum tile of `PaeoniaCard` and the drawing widget, in one of its tones.
    func paeoniaTileSurface(_ tone: PaeoniaTileTone = .plain) -> some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)

        // The shadow comes from the filled shape, which has the card's outline. A shadow on the
        // whole card renders every card offscreen in each frame of a scroll.
        return clipShape(shape)
            .background {
                shape.fill(.paeoniaBackgroundPrimary)
                    .shadow(color: tone.shadow, radius: 18, x: 0, y: tone == .plain ? 10 : 6)
            }
            .overlay { shape.stroke(tone.edge, lineWidth: tone.edgeWidth) }
    }
}

/// How a plum tile's edge and shadow look for what it holds. The fill is always the page's
/// plum: a whole card in another hue looks out of place, so the color stays in the edge.
enum PaeoniaTileTone: Equatable {
    /// A thin edge and a soft shadow.
    case plain
    /// A pink edge and glow while content waits for this person.
    case attention
    /// A lavender edge and glow, like the daily card's wax seal, for something the partner
    /// left that opens once this person answers too.
    case partnerWaiting

    var edge: Color {
        switch self {
        case .plain: .paeoniaBorder
        case .attention: .paeoniaAccentEdge
        case .partnerWaiting: Color.paeoniaPartnerWaiting.paeoniaShade(.strong)
        }
    }

    var edgeWidth: CGFloat { self == .plain ? PaeoniaRadius.strokeDefault : PaeoniaRadius.strokeEmphasis }

    var shadow: Color {
        switch self {
        case .plain: Color.paeoniaShadow.paeoniaShade(.soft)
        case .attention: .paeoniaAccentGlow
        case .partnerWaiting: Color.paeoniaPartnerWaiting.paeoniaShade(.soft)
        }
    }
}
