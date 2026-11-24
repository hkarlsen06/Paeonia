import SwiftUI

/// How long ago the partner's place on Home's map was recorded, such as "3 hr. ago", under their
/// portrait. A fresh place needs no age, so the line shows only once the place is `shownAfter` old.
/// VoiceOver hears the age with the distance in the bar (`HomeMapDistanceLine`).
struct PartnerLocationAge: View {
    let capturedAt: Date
    /// The line's height, 0 while it is hidden, so the story pill under it can make room.
    var onHeight: (CGFloat) -> Void = { _ in }

    private static let shownAfter: TimeInterval = 10 * 60

    var body: some View {
        TimelineView(.everyMinute) { context in
            if context.date.timeIntervalSince(capturedAt) >= Self.shownAfter {
                Text(capturedAt, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextSecondary)
                    .lineLimit(1)
                    .fixedSize()
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                    .accessibilityHidden(true)
                    // A tap goes through to the portrait under it.
                    .allowsHitTesting(false)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
    }
}
