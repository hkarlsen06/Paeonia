import SwiftUI

/// When the partner last had Paeonia open, such as "24 min. ago", under their portrait on the Us
/// tab. Nothing shows while they have it open, under a minute after they left, or while either of
/// the two hides it ("Show when I'm here"). How old their place on the map is shows in the sheet
/// about them (`PartnerStatusSheet`).
struct PartnerLastInApp: View {
    let lastInAppAt: Date
    /// The line's height, also in the minute before it shows, so the story pill under it stays put.
    var onHeight: (CGFloat) -> Void = { _ in }

    private static let shownAfter: TimeInterval = 60

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.storyScale) private var scale
    /// At accessibility sizes the line wraps at this width, about a portrait's, which still holds
    /// "siden" whole. 44 points at the default size is about 146 at the largest.
    @ScaledMetric(relativeTo: .caption) private var accessibleWidth: CGFloat = 44

    var body: some View {
        MinuteView { now in
            let isShown = now.timeIntervalSince(lastInAppAt) >= Self.shownAfter
            line
                .opacity(isShown ? 1 : 0)
                .accessibilityHidden(!isShown)
                .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isShown)
        }
        // Covering Home with a story leaves this measurement valid. On return
        // the size may be identical, so there would be no new geometry change.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
    }

    private var line: some View {
        // Written out here, because `Text(_:format:)` keeps its old words while the date is the same.
        Text(verbatim: lastInAppAt.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
            .font(PaeoniaTypography.caption.weight(.semibold).scaled(by: scale))
            .foregroundStyle(.paeoniaTextPrimary)
            // One line runs off the screen at accessibility sizes, since the portrait can sit
            // near its edge.
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? accessibleWidth : nil)
            .padding(.horizontal, PaeoniaSpacing.space8 * scale)
            .padding(.vertical, PaeoniaSpacing.space4 * scale)
            .background(
                Color.paeoniaBackgroundSecondary.paeoniaShade(.strong),
                in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius16 * scale, style: .continuous)
            )
            // Keeps the words on their pill while both change size.
            .geometryGroup()
            .accessibilityLabel(Text(.homePartnerLastInAppAccessibility(
                lastInAppAt.formatted(.relative(presentation: .named, unitsStyle: .wide))
            )))
            // A tap goes through to the portrait under it.
            .allowsHitTesting(false)
    }
}
