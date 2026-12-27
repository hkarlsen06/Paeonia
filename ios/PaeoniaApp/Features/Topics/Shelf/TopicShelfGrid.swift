import SwiftUI

/// Every topic as a tactile card, two across on iPhone, in the order given. The Topics
/// shelf, the calm Questions tab and the round picker on a call show it.
struct TopicShelfGrid: View {
    let topics: [TopicSummary]
    let newQuestionCount: (String) -> Int
    let onOpenTopic: (String) -> Void
    /// The round picker's state of each topic. The shelf leaves every topic open.
    var roundStart: ((String) -> TopicRoundStart)?

    @ScaledMetric(relativeTo: .body) private var minimumWidth: CGFloat = 158
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // Names, subtitles and the accessibility badge make each row a different height.
        PaeoniaAdaptiveGrid(
            minimumColumnWidth: dynamicTypeSize.isAccessibilitySize
                ? PaeoniaSpacing.wideContentWidth : max(158, minimumWidth),
            columnSpacing: PaeoniaSpacing.space12,
            rowSpacing: PaeoniaSpacing.space12,
            // A two-line name would otherwise make its card end a little below its neighbors.
            fillsRows: true
        ) {
            ForEach(topics) { topic in
                Button {
                    onOpenTopic(topic.id)
                } label: {
                    TopicShelfCard(
                        topic: topic, newCount: newQuestionCount(topic.id), isDone: roundStart?(topic.id) == .done,
                        isLoading: roundStart?(topic.id) == .loading
                    )
                }
                .buttonStyle(.paeoniaPressableCard)
                .disabled(roundStart.map { $0(topic.id) == .loading || $0(topic.id) == .done } ?? false)
                .accessibilityIdentifier("topics.card.\(topic.id)")
            }
        }
    }
}
