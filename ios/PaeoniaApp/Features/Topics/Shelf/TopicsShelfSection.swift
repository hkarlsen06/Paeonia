import SwiftUI

/// Every topic on the Questions tab while nothing waits for this person, in place of
/// the Topics card, so one tap opens a topic. The heading opens the Topics shelf.
struct TopicsShelfSection: View {
    let content: TopicsCardContent

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Button(action: content.onOpen) {
                TopicsHeading()
                .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableRow)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("questions.topicsHeading")

            TopicShelfGrid(
                topics: content.shelfTopics,
                newQuestionCount: content.newQuestionCount,
                onOpenTopic: content.onOpenTopic
            )
        }
    }
}
