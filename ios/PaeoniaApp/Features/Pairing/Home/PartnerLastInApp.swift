import SwiftUI

/// When the partner last had Paeonia open, such as "24 min. ago", under their portrait on the Us
/// tab. Nothing shows while they have it open, under a minute after they left, or while either of
/// the two hides it ("Show when I'm here"). How old their place on the map is shows in the sheet
/// about them (`PartnerStatusSheet`).
struct PartnerLastInApp: View {
    let lastInAppAt: Date
    /// The line's height, 0 while it is hidden, so the story pill under it can make room.
    var onHeight: (CGFloat) -> Void = { _ in }

    private static let shownAfter: TimeInterval = 60

    var body: some View {
        TimelineView(.everyMinute) { context in
            if context.date.timeIntervalSince(lastInAppAt) >= Self.shownAfter {
                Text(lastInAppAt, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextSecondary)
                    .lineLimit(1)
                    .fixedSize()
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                    .accessibilityLabel(Text(.homePartnerLastInAppAccessibility(
                        lastInAppAt.formatted(.relative(presentation: .named, unitsStyle: .wide))
                    )))
                    // A tap goes through to the portrait under it.
                    .allowsHitTesting(false)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
        // Gone while the partner is in the app, so the pill does not keep its room.
        .onDisappear { onHeight(0) }
    }
}
