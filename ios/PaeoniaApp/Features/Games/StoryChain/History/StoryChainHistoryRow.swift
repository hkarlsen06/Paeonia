import SwiftUI

/// One finished story in "Our stories": the title in serif, the first line, and
/// when it finished and how long it is. A filled star shows when this person
/// starred it.
struct StoryChainHistoryRow: View {
    let item: RemoteStoryChainHistoryItem
    let isStarred: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private static let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous)

    var body: some View {
        HStack(alignment: .top, spacing: PaeoniaSpacing.space12) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(verbatim: item.title)
                    .font(PaeoniaTypography.collectionTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Text(verbatim: item.firstLine)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)
                Text(verbatim: caption)
                    .font(PaeoniaTypography.caption)
                    .monospacedDigit()
                    .foregroundStyle(.paeoniaTextTertiary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: PaeoniaSpacing.space12) {
                StoredReactionBadge(target: .storyChainStory(item.id))
                if isStarred {
                    Image(systemName: "star.fill")
                        .foregroundStyle(.paeoniaCelebration)
                        .accessibilityLabel(Text(.favoritesStarred))
                        .transition(reduceMotion ? .opacity : .paeoniaPop)
                }
            }
            // The title's first line, so the marks sit beside its middle with or without a reaction.
            .frame(minHeight: PaeoniaSpacing.space24)
        }
        .padding(PaeoniaSpacing.cardContentPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.paeoniaSurfaceSecondary, in: Self.shape)
        .contentShape(Self.shape)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("storyChain.history.row")
    }

    /// "Oct 13 · 14 lines".
    private var caption: String {
        let date = item.finishedAt.formatted(.dateTime.month(.abbreviated).day())
        let lines = String(localized: .storyChainHistoryRowLines(item.lineCount))
        return "\(date) \u{00B7} \(lines)"
    }
}
