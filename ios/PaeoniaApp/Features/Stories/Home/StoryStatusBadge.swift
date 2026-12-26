import SwiftUI

/// Text and shape identify story state even when a portrait has colorful decorations.
struct StoryStatusBadge: View {
    let ring: StoryRingState

    var body: some View {
        if ring != .noStory {
            Label {
                Text(ring == .unseen ? .storiesHomeNewStory : .storiesHomeViewStory)
            } icon: {
                Image(systemName: ring == .unseen ? "play.fill" : "eye")
            }
            .modifier(StoryBadgeStyle(isHighlighted: ring == .unseen))
            .accessibilityHidden(true)
        }
    }
}

/// Shared capsule treatment for story status and the add action below decorated portraits.
struct StoryBadgeStyle: ViewModifier {
    var isHighlighted = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.storyScale) private var scale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.radius16 * scale, style: .continuous)
        let side = dynamicTypeSize.isAccessibilitySize ? PaeoniaSpacing.space4 : PaeoniaSpacing.space8
        content
            .labelStyle(StoryActionLabelStyle(compact: dynamicTypeSize.isAccessibilitySize, scale: scale))
            .font(PaeoniaTypography.caption.weight(.semibold).scaled(by: scale))
            .padding(.horizontal, side * scale)
            .padding(.vertical, PaeoniaSpacing.space4 * scale)
            .foregroundStyle(isHighlighted ? .paeoniaTextInverse : .paeoniaTextPrimary)
            .background { if isHighlighted { shape.fill(.paeoniaAccentPrimary) } }
            .paeoniaGlassEffect(isHighlighted ? nil : .regular, in: shape)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct StoryActionLabelStyle: LabelStyle {
    let compact: Bool
    let scale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        // Keep one title as the label reflows so it keeps its accessibility focus.
        let layout = compact
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space2))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space4 * scale))
        layout {
            icon(configuration)
            configuration.title
        }
    }

    private func icon(_ configuration: Configuration) -> some View {
        configuration.icon
            .imageScale(compact ? .small : .medium)
            .accessibilityHidden(true)
    }
}
