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

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous)
        content
            .labelStyle(StoryActionLabelStyle(compact: dynamicTypeSize.isAccessibilitySize))
            .font(PaeoniaTypography.caption.weight(.semibold))
            .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? PaeoniaSpacing.space4 : PaeoniaSpacing.space8)
            .padding(.vertical, PaeoniaSpacing.space4)
            .foregroundStyle(isHighlighted ? .paeoniaTextInverse : .paeoniaTextPrimary)
            .background { if isHighlighted { shape.fill(.paeoniaAccentPrimary) } }
            .paeoniaGlassEffect(isHighlighted ? nil : .regular, in: shape)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(StoryPillTextSize())
    }
}

private struct StoryActionLabelStyle: LabelStyle {
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        // Keep one title as the label reflows so it keeps its accessibility focus.
        let layout = compact
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space2))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space4))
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
