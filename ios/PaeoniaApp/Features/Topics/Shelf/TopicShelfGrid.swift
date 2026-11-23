import SwiftUI

/// Every topic as a tactile card, two across on iPhone, in the order given. The Topics
/// shelf, the calm Questions tab and the round picker on a call show it.
struct TopicShelfGrid: View {
    let topics: [TopicSummary]
    let newQuestionCount: (String) -> Int
    let onOpenTopic: (String) -> Void
    /// The round picker's state of each topic. The shelf leaves every topic open.
    var roundStart: ((String) -> TopicRoundStart)?

    private let columns = [GridItem(.adaptive(minimum: 158), spacing: PaeoniaSpacing.space12)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: PaeoniaSpacing.space12) {
            ForEach(topics) { topic in
                Button {
                    onOpenTopic(topic.id)
                } label: {
                    TopicShelfCard(
                        topic: topic, newCount: newQuestionCount(topic.id), isDone: roundStart?(topic.id) == .done
                    )
                }
                .buttonStyle(.paeoniaPressableCard)
                .disabled(roundStart.map { $0(topic.id) == .loading || $0(topic.id) == .done } ?? false)
                .accessibilityIdentifier("topics.card.\(topic.id)")
            }
        }
    }
}
