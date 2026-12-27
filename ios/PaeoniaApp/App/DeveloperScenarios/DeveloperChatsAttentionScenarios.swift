#if DEBUG
import SwiftUI

nonisolated extension DeveloperScenario {
    static let chatsAttention = DeveloperScenario(
        "chats-attention", "Chats · attention", "An unread reply to an older story above handled questions", .questions
    ) { _ in DeveloperChatsAttentionHost(answered: false) }

    static let chatsAttentionAnswered = DeveloperScenario(
        "chats-attention-answered", "Chats · answered daily",
        "Themes and unread chats after answering today", .questions
    ) { _ in DeveloperChatsAttentionHost(answered: true) }

    static let chatsQuestionRows = DeveloperScenario(
        "chats-question-rows", "Chats · question cards",
        "Every state of a question card, a topic question and a long name", .questions
    ) { _ in DeveloperQuestionRowsHost() }

    static let chatsCallCards = DeveloperScenario(
        "chats-call-cards", "Chats · Just us after a call",
        "A new and a read message, then who called: an own call without an answer and with one, and the "
            + "partner's missed and seen. `-avatar-frame-partner` adds a frame", .questions
    ) { _ in DeveloperCallCardsHost() }
}

private struct DeveloperCallCardsHost: View {
    private let me = UUID()
    private let partner = UUID()

    var body: some View {
        ScrollView {
            VStack(spacing: PaeoniaSpacing.space12) {
                card(from: partner, message: "Miss you", isUnread: true)
                card(from: partner, message: "Miss you")
                card(from: me, .init(outcome: .missed, durationSeconds: nil))
                card(from: me, .init(outcome: .completed, durationSeconds: 720))
                card(from: partner, .init(outcome: .missed, durationSeconds: nil), isUnread: true)
                card(from: partner, .init(outcome: .missed, durationSeconds: nil))
                card(from: partner, .init(outcome: .completed, durationSeconds: 720))
            }
            .padding(PaeoniaSpacing.space16)
        }
        .paeoniaTabBackdrop()
        .preferredColorScheme(.dark)
    }

    private func card(
        from sender: UUID, _ call: ThreadChatCall? = nil, message: String? = nil, isUnread: Bool = false
    ) -> some View {
        CoupleChatCard(
            participants: DailyChallengeParticipants(
                currentUserID: me, currentDisplayName: "Alex", partnerUserID: partner, partnerDisplayName: "Robin"
            ),
            summary: ThreadChatSummary(
                threadID: UUID(), coupleID: UUID(), subject: .couple, createdAt: .now, updatedAt: .now,
                lastMessageID: UUID(), lastMessageAt: .now, lastMessageSenderUserID: sender,
                lastMessageBody: message, lastMessageCall: call
            ),
            isUnread: isUnread, onOpen: {}
        )
    }
}

private struct DeveloperQuestionRowsHost: View {
    private let playlist =
        "Which three songs would make a playlist for how today feels? Write the titles or share a screenshot."
    private let memory = "What is a favourite memory of the two of you from this month?"
    private let songs = "Here Comes the Sun, Dreams and Golden Hour"

    var body: some View {
        ScrollView {
            VStack(spacing: PaeoniaSpacing.space12) {
                row(playlist, own: true, preview: ownAnswer)
                row(playlist, own: true, preview: ownAnswer, partnerName: "Maximiliane-Sophie")
                row(memory, partner: true)
                row(memory, partner: true, partnerName: "Maximiliane-Sophie")
                row(memory, own: true, partner: true, preview: sealedAnswer, isNew: true)
                row("Where would you go tomorrow?", own: true, preview: ownAnswer, topic: "Travel and places")
                row(memory)
                row(memory, own: true, partner: true, preview: message, revealed: true)
                row(playlist, own: true, partner: true, revealed: true)
                row(
                    "Where would you go tomorrow?", own: true, partner: true, preview: message,
                    topic: "Travel and places", revealed: true
                )
            }
            .padding(PaeoniaSpacing.space16)
        }
        .paeoniaTabBackdrop()
        .preferredColorScheme(.dark)
    }

    private var ownAnswer: DailyRowPreview {
        DailyRowPreview(isOwn: true, sender: "Alex", body: songs, isSealed: false)
    }

    private var message: DailyRowPreview {
        DailyRowPreview(
            isOwn: false, sender: "Robin",
            body: "That was the best day. I still have the ticket from the little train in my wallet",
            isSealed: false, status: .read
        )
    }

    private var sealedAnswer: DailyRowPreview {
        DailyRowPreview(isOwn: false, sender: "Robin", body: "The lake walk in the rain", isSealed: true)
    }

    private func row(
        _ prompt: String, own: Bool = false, partner: Bool = false, preview: DailyRowPreview? = nil,
        isNew: Bool = false, topic: String? = nil, partnerName: String = "Robin", revealed: Bool = false
    ) -> some View {
        var question = previewDailyQuestion(
            coupleDayID: UUID(), isCurrentDay: false, prompt: prompt, short: prompt, partnerAnswered: partner,
            canViewPartnerAnswer: revealed
        )
        if own { question.ownAnswer = DailyQuestionAnswerSummary(id: UUID(), answeredAt: .now) }
        return DailyChallengeReadCard(
            question: question,
            participants: DailyChallengeParticipants(
                currentUserID: UUID(), currentDisplayName: "Alex",
                partnerUserID: UUID(), partnerDisplayName: partnerName
            ),
            preview: preview, activityDate: .now, hasNewPartnerAnswer: isNew, onOpen: {}, topicTitle: topic
        )
    }
}

private struct DeveloperChatsAttentionHost: View {
    let answered: Bool
    @State private var model = DailyChallengeViewModel(service: PreviewDailyChallengeService())
    private let partnerID = UUID()
    private let coupleID = UUID()

    private var conversation: SubjectConversation {
        let posted = Date(timeIntervalSince1970: 1_767_268_800)
        let story = Story(
            id: UUID(uuidString: "12345678-1234-1234-1234-123456789abc") ?? UUID(),
            authorUserID: partnerID, mediaAssetID: UUID(), caption: "Our winter walk", createdAt: posted
        )
        return SubjectConversation(
            subject: .story(story),
            summary: ThreadChatSummary(
                threadID: story.id, coupleID: coupleID, subject: .story(story.id),
                createdAt: posted, updatedAt: .now, lastMessageID: story.id,
                lastMessageAt: .now, lastMessageSenderUserID: partnerID,
                lastMessageBody: "Thinking about this today"
            ),
            isUnread: true
        )
    }

    private var topics: TopicsCardContent {
        let topic = TopicSummary(RemoteTopicSummary(
            topicKey: "travel_and_places", collectionID: coupleID, sortOrder: 1, isPrivate: false,
            titleEN: "Travel and places", subtitleEN: "Places together",
            titleNB: "Reiser og steder", subtitleNB: "Steder sammen",
            totalCount: 21, togetherCount: 10, forYouCount: 0, waitingForPartnerCount: 0
        ))
        return TopicsCardContent(
            topics: [topic], hook: nil, isShown: true, onOpen: {}
        )
    }

    var body: some View {
        NavigationStack {
            DailyChallengeScreen(
                viewModel: model, conversations: [conversation],
                storyPeople: StoryPeople(currentName: "Alex", partnerName: "Robin"),
                topicsCard: answered ? topics : nil
            )
        }
        .environment(PaeoniaBannerCenter())
        // A couple and both people, so the pinned couple chat card shows, still empty.
        .environment(\.threadChatContext, ThreadChatContext(coupleID: coupleID, participants: model.participants))
        .preferredColorScheme(.dark)
        .task {
            await model.configure(
                participants: DailyChallengeParticipants(
                    currentUserID: PreviewDailyChallengeService.userID, currentDisplayName: "Alex",
                    partnerUserID: partnerID, partnerDisplayName: "Robin"
                )
            )
            if answered {
                let snapshot = model.snapshot
                model.snapshot = DailyChallengeSnapshot(
                    currentUserID: snapshot.currentUserID, coupleDayID: snapshot.coupleDayID,
                    questions: snapshot.questions.map { question in
                        var question = question
                        if question.isCurrentDay {
                            question.ownAnswer = DailyQuestionAnswerSummary(id: UUID(), answeredAt: .now)
                        }
                        return question
                    },
                    refreshedAt: snapshot.refreshedAt, anchorTimeZoneID: snapshot.anchorTimeZoneID
                )
            }
        }
    }
}
#endif
