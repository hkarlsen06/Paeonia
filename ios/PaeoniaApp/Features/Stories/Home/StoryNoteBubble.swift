import SwiftUI

nonisolated extension VerticalAlignment {
    private enum ThoughtBubbleBase: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[.bottom]
        }
    }

    /// The bottom edge of a thought bubble's body, above its dots. The body rests on the
    /// avatar there, and the dots reach down into the avatar.
    static let thoughtBubbleBase = VerticalAlignment(ThoughtBubbleBase.self)
}

/// A thought bubble that sits on top of a Home avatar with the person's note. Without a
/// note, your own bubble shows a quiet "Note..." that opens the editor.
struct StoryNoteBubble: View {
    /// Nil shows the placeholder.
    let text: String?
    let width: CGFloat

    nonisolated static let maxWidth: CGFloat = 92
    /// A note shows at most this many lines on Home.
    nonisolated static let maxLines = 2

    @Environment(\.storyScale) private var scale

    var body: some View {
        ThoughtBubble(dotSize: ThoughtBubbleMetrics.compactDotSize * scale, isOutlined: true) {
            textBody
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Reserves the body's actual height while the visible bubble overlaps the portrait.
    var bodySpace: some View {
        textBody
            .hidden()
            .accessibilityHidden(true)
    }

    private var textBody: some View {
        // The portrait proposes its own diameter to the overlay. The marker has more
        // space beside it. Reserve exactly the width the visible text will use.
        WrappedWidth(maxWidth: width) {
            Group {
                if let text {
                    Text(verbatim: text)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .lineLimit(Self.maxLines)
                } else {
                    Text(.storiesNotePlaceholder)
                        .fontWeight(.medium)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .fixedSize()
                }
            }
            .modifier(BodyStyle())
        }
    }

    private struct BodyStyle: ViewModifier {
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        @Environment(\.storyScale) private var scale

        func body(content: Content) -> some View {
            let inset = dynamicTypeSize.isAccessibilitySize ? PaeoniaSpacing.space4 : PaeoniaSpacing.space12
            content
                .font(PaeoniaTypography.caption.scaled(by: scale))
                .multilineTextAlignment(.center)
                .padding(.horizontal, inset * scale)
                .padding(.vertical, PaeoniaSpacing.space8 * scale)
        }
    }
}

/// A rounded bubble around `content` with two dots under it, the bigger one near the
/// left edge and the smaller one below it and to the right, leading down to an avatar.
struct ThoughtBubble<Content: View>: View {
    /// The bigger dot's diameter. The rest of the bubble scales with it.
    let dotSize: CGFloat
    var isOutlined = false
    @ViewBuilder let content: Content

    /// How much bigger than the Home bubble this one is. Corners scale with it.
    private var scale: CGFloat { dotSize / ThoughtBubbleMetrics.compactDotSize }
    private var smallDotSize: CGFloat { dotSize * ThoughtBubbleMetrics.smallDotRatio }

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            content
                .background(
                    RoundedRectangle(cornerRadius: PaeoniaRadius.radius16 * scale, style: .continuous)
                        .fill(.paeoniaSurfaceHighlight)
                )
                .overlay {
                    if isOutlined {
                        RoundedRectangle(cornerRadius: PaeoniaRadius.radius16 * scale, style: .continuous)
                            .strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault)
                            .allowsHitTesting(false)
                    }
                }
                .alignmentGuide(.thoughtBubbleBase) { $0[.bottom] }
            // The bigger dot is one dot in from the left edge. The smaller one starts
            // where the bigger one ends, so the pair leads down and to the right.
            Circle()
                .fill(.paeoniaSurfaceHighlight)
                .frame(width: dotSize, height: dotSize)
                .padding(.leading, dotSize)
            Circle()
                .fill(.paeoniaSurfaceHighlight)
                .frame(width: smallDotSize, height: smallDotSize)
                .padding(.leading, dotSize * 2)
        }
        // Lifts the bubble off the avatar and the background behind it.
        .compositingGroup()
        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: PaeoniaSpacing.space4 * scale)
    }
}

/// The sizes every thought bubble shares.
nonisolated enum ThoughtBubbleMetrics {
    /// The bigger dot under a bubble over a Home avatar.
    static let compactDotSize: CGFloat = 9
    /// The smaller dot compared to the bigger one, as in the Instagram note bubble.
    static let smallDotRatio: CGFloat = 0.55
}

extension View {
    /// Rests `bubble`'s body on top of this avatar, its dots reaching into the avatar.
    /// The bubble takes no room in the layout.
    func storyNoteBubble<Bubble: View>(clearance: CGFloat = 0, @ViewBuilder _ bubble: () -> Bubble) -> some View {
        overlay(alignment: .top) {
            bubble()
                .alignmentGuide(.top) { $0[.thoughtBubbleBase] + clearance }
        }
    }
}

/// Wraps its content at `maxWidth` and takes the width the wrapped lines need, not the
/// whole `maxWidth`, so a bubble hugs a note that wraps. A frame can't do this: it takes
/// the full width as soon as one line is too long.
struct WrappedWidth: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
