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

    private var columns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize { return [GridItem(.flexible())] }
        return [GridItem(.adaptive(minimum: max(158, minimumWidth)), spacing: PaeoniaSpacing.space12)]
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: PaeoniaSpacing.space12) {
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
