import SwiftUI

/// The words and three arrows beside the chat's edge while the swipe lesson plays. The arrows
/// light up one after another toward the middle of the screen, the way the finger moves.
struct CoupleChatSwipeHint: View {
    /// When the first pulse starts. Before it, and after the last, the arrows rest.
    let startedAt: Date

    static let cycle: TimeInterval = 1.1
    static let cycles = 3
    private static let arrows = 3
    /// How long the pulse takes to reach the next arrow.
    private static let stagger: TimeInterval = 0.12
    /// How long one arrow takes to light up and fade again.
    private static let pulse: TimeInterval = 0.5
    private static let restingOpacity = 0.2
    private static let peakOpacity = 0.9

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            Text(.chatsCoupleChatSwipeHint)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 200)
                .fixedSize(horizontal: false, vertical: true)
            TimelineView(.animation) { context in
                HStack(spacing: PaeoniaSpacing.space2) {
                    ForEach(0..<Self.arrows, id: \.self) { index in
                        Image(systemName: "chevron.left")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.paeoniaAccentPrimary)
                            .accessibilityHidden(true)
                            // The arrow beside the edge lights first.
                            .opacity(opacity(ofArrowFromEdge: Self.arrows - 1 - index, at: context.date))
                    }
                }
            }
        }
        .padding(.horizontal, PaeoniaSpacing.space16)
        .padding(.vertical, PaeoniaSpacing.space12)
        .glassEffect(.regular, in: Capsule())
        .allowsHitTesting(false)
    }

    private func opacity(ofArrowFromEdge rank: Int, at date: Date) -> Double {
        let elapsed = date.timeIntervalSince(startedAt)
        guard elapsed >= 0, elapsed < Self.cycle * Double(Self.cycles) else { return Self.restingOpacity }
        let time = elapsed.truncatingRemainder(dividingBy: Self.cycle) - Self.stagger * Double(rank)
        guard time > 0, time < Self.pulse else { return Self.restingOpacity }
        return Self.restingOpacity + (Self.peakOpacity - Self.restingOpacity) * sin(.pi * time / Self.pulse)
    }
}
