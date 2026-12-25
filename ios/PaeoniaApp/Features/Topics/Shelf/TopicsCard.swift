import SwiftUI

/// Topic navigation on the Chats tab. It opens the Topics shelf,
/// says what the partner answered (`TopicsHook`), and shows the three topics with the
/// most going on. It is quieter than the daily card above it and glows only while
/// something waits for this person.
struct TopicsCard: View {
    let topics: [TopicSummary]
    let hook: TopicsHook?
    let partnerName: String
    let partnerPhotoAssetID: UUID?
    let onOpen: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)

    var body: some View {
        Button(action: onOpen) {
            cardContent
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("questions.topicsCard")
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            TopicsHeading()

            hookLine

            if !topics.isEmpty {
                HStack(spacing: PaeoniaSpacing.space8) {
                    ForEach(topics) { topic in
                        chip(topic)
                    }
                }
            }
        }
        .padding(PaeoniaSpacing.cardContentPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paeoniaTileSurface(hook == nil ? .plain : .attention)
        .contentShape(shape)
    }

    @ViewBuilder
    private var hookLine: some View {
        if let hook {
            HStack(spacing: PaeoniaSpacing.space8) {
                PaeoniaCoupleAvatar(
                    mediaAssetID: partnerPhotoAssetID,
                    name: partnerName,
                    tint: .paeoniaPartner,
                    size: 22,
                    isCurrentUser: false
                )
                .accessibilityHidden(true)
                Text(hook.text)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text(.topicsCardIdle)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A small tile per topic: its picture and its ring. VoiceOver reads the card's
    /// lines instead.
    private func chip(_ topic: TopicSummary) -> some View {
        let tint = TopicStyle.tint(for: topic.id)
        return VStack(spacing: PaeoniaSpacing.space4) {
            TopicArtwork(topicKey: topic.id, height: 34, playsBeat: false)
                .frame(height: 38)
            HStack(spacing: PaeoniaSpacing.space4) {
                TopicProgressRing(progress: topic.progress, tint: tint, size: 11, lineWidth: 2)
                Text(verbatim: "\(topic.togetherCount)/\(topic.totalCount)")
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .paeoniaRollingNumber(Double(topic.togetherCount))
                    .animation(reduceMotion ? nil : PaeoniaMotion.meaningfulMoment, value: topic.togetherCount)
            }
        }
        .padding(.vertical, PaeoniaSpacing.space8)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(
                colors: [tint.paeoniaShade(.medium), .paeoniaSurfacePrimary], startPoint: .top, endPoint: .bottom
            ),
            in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
        )
        .accessibilityHidden(true)
    }
}

/// What the Questions tab needs from the topics: the Topics card, the shelf's grid it
/// shows instead while the tab is calm, and the topic questions waiting for this
/// person, which its list shows with the daily ones. `isShown == false` leaves the
/// topics out, such as before they have loaded once.
struct TopicsCardContent {
    /// The few topics the compact card shows.
    let topics: [TopicSummary]
    let hook: TopicsHook?
    let isShown: Bool
    /// Opens the Topics shelf.
    let onOpen: () -> Void
    /// Every topic in the shelf's order, for the grid.
    let shelfTopics: [TopicSummary]
    let newQuestionCount: (String) -> Int
    /// Opens one topic, by key.
    let onOpenTopic: (String) -> Void
    var waitingQuestions: [DailyChallengeQuestion] = []
    /// Every topic's name by key, for the waiting questions' rows.
    var topicTitles: [String: String] = [:]

    func title(of question: DailyChallengeQuestion) -> String? {
        question.topicKey.flatMap { topicTitles[$0] }
    }
}

struct TopicsHeading: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(.topicsCardTitle)
                .font(PaeoniaTypography.collectionTitle)
                .foregroundStyle(.paeoniaTextPrimary)
            Spacer(minLength: PaeoniaSpacing.space8)
            Image(systemName: "chevron.right")
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextTertiary)
                .accessibilityHidden(true)
        }
    }
}
