#if DEBUG
import SwiftUI

/// The screens that say who wrote a line, with lines from both partners, short and long, so
/// their avatars and the edges beside them can be checked together.
nonisolated extension DeveloperScenario {
    static let whoWrote: [DeveloperScenario] = [
        whoWroteChats, whoWroteMemory, whoWroteSearch, whoWroteDrawing, whoWroteQuotes,
    ]

    static let whoWroteChats = DeveloperScenario(
        "who-wrote-chats", "Chats · who wrote", "Newest lines from both partners in every kind of chat", .questions
    ) { _ in DeveloperWhoWroteHost { DeveloperWhoWroteChats() } }

    static let whoWroteMemory = DeveloperScenario(
        "who-wrote-memory", "Memory · who wrote", "A memory whose chat ends with your own message", .memories
    ) { _ in
        DeveloperWhoWroteHost(summaries: [DeveloperWhoWroteFixture.memorySummary]) {
            DeveloperMemoryDetailScenarioView()
        }
    }

    static let whoWroteSearch = DeveloperScenario(
        "who-wrote-search", "Search · who wrote", "Matches in messages from both partners", .questions
    ) { _ in DeveloperWhoWroteHost { DeveloperWhoWroteSearch() } }

    static let whoWroteDrawing = DeveloperScenario(
        "who-wrote-drawing", "Saved drawing · who drew it", "Your own starred drawing, without its file", .widget
    ) { _ in DeveloperWhoWroteHost { DeveloperWhoWroteDrawing() } }

    static let whoWroteQuotes = DeveloperScenario(
        "who-wrote-quotes", "Chat · quoted lines", "Replies to your own and your partner's messages", .questions
    ) { _ in DeveloperWhoWroteHost { DeveloperWhoWroteQuotes() } }
}

private enum DeveloperWhoWroteFixture {
    static let me = DeveloperScenarioFixture.currentUserID
    static let partner = DeveloperScenarioFixture.partnerUserID
    static let storyID = UUID(uuidString: "3a0e0000-0000-4000-8000-000000000001") ?? UUID()

    static let participants = DailyChallengeParticipants(
        currentUserID: me, currentDisplayName: "Alex", currentProfilePhotoAssetID: DeveloperAvatarFixture.ownPhoto,
        partnerUserID: partner, partnerDisplayName: "Robin",
        partnerProfilePhotoAssetID: DeveloperAvatarFixture.partnerPhoto, coupleID: DeveloperScenarioFixture.coupleID
    )

    static let people = StoryPeople(
        currentUserID: me, currentName: "Alex", currentPhotoAssetID: DeveloperAvatarFixture.ownPhoto,
        partnerUserID: partner, partnerName: "Robin", partnerPhotoAssetID: DeveloperAvatarFixture.partnerPhoto
    )

    static func summary(
        _ subject: ThreadChatSubject, from sender: UUID, _ body: String, opened: Bool = false
    ) -> ThreadChatSummary {
        let id = UUID()
        let now = Date.now
        let isRead = opened && sender == partner
        return ThreadChatSummary(
            threadID: id, coupleID: DeveloperScenarioFixture.coupleID, subject: subject,
            createdAt: now, updatedAt: now, lastMessageID: id, lastMessageAt: now,
            lastMessageSenderUserID: sender, lastMessageBody: body,
            viewerReadThroughAt: isRead ? now : nil, viewerReadThroughMessageID: isRead ? id : nil,
            lastMessageOpened: sender == me ? opened : nil
        )
    }

    static let coupleSummary = summary(.couple, from: me, "Jeg nynner den fortsatt", opened: true)
    static let memorySummary = summary(
        .memory(DeveloperMemoryGalleryFixture.memoryID), from: me,
        "Husker du at vi gikk oss bort tre ganger før vi fant kafeen?"
    )

    static let story = Story(
        id: storyID, authorUserID: partner, mediaAssetID: DeveloperAvatarFixture.storyPhoto,
        caption: "Vinterturen", createdAt: .now
    )

    static var conversations: [SubjectConversation] {
        let long = "Jeg har tenkt på den turen i hele dag, særlig den lille kafeen nede ved vannet"
        var rows = [
            SubjectConversation(
                subject: .story(story), summary: summary(.story(storyID), from: partner, long), isUnread: true
            )
        ]
        if let memory = DeveloperMemoryGalleryFixture.records().first {
            rows.append(SubjectConversation(subject: .memory(memory), summary: memorySummary, isUnread: false))
        }
        return rows
    }

    /// One chat that ends with your line, one that ends with the partner's, and an answer not opened yet.
    static let questions = [
        previewHistoryQuestion(
            localDate: "2026-12-23", prompt: "Hva fikk deg til å le i dag?",
            ownText: "Lydmeldingen din", partnerText: "Hunden på trikken", currentUserID: me, partnerUserID: partner
        ),
        previewHistoryQuestion(
            localDate: "2026-12-22", prompt: "Hva gleder du deg til?",
            ownText: "Langhelgen", partnerText: "Å lage den pastaen igjen", currentUserID: me, partnerUserID: partner
        ),
        previewHistoryQuestion(
            localDate: "2026-12-21", prompt: "Hvilken sang minner deg om oss?",
            ownText: "Den fra bilturen", partnerText: "Den du alltid nynner på kjøkkenet",
            currentUserID: me, partnerUserID: partner, partnerAnswerDelay: 60, partnerAnswerSeen: false
        ),
    ]

    static func message(_ index: Int, from sender: UUID, _ body: String, replyTo: Int? = nil) -> ThreadChatMessage {
        ThreadChatMessage(
            id: messageID(index), threadID: coupleSummary.threadID, subjectID: ThreadChatSubject.couple.id,
            senderUserID: sender, body: body, createdAt: .now.addingTimeInterval(Double(index - 10) * 240),
            clientOperationID: nil, delivery: .sent, replyTo: replyTo.map { .message(messageID($0)) }
        )
    }

    static func messageID(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "3a0e0000-0000-4000-8000-%012d", 100 + index)) ?? UUID()
    }

    static let messages = [
        message(0, from: me, "Skal vi ta den lange turen rundt vannet på søndag, hvis det ikke regner?"),
        message(1, from: partner, "Ja! Jeg tar med kakao", replyTo: 0),
        message(2, from: partner, "Og de tykke sokkene"),
        message(3, from: me, "Du husker alt", replyTo: 2),
        message(4, from: me, "Glem ikke lua", replyTo: 0),
    ]
}

/// Both photos and the couple's chat summaries around a production screen.
private struct DeveloperWhoWroteHost<Content: View>: View {
    var summaries = [DeveloperWhoWroteFixture.coupleSummary]
    @ViewBuilder let content: Content
    @State private var context = ThreadChatContext()
    @State private var styling = AvatarStylingModel(gateway: nil)

    var body: some View {
        content
            .environment(PaeoniaBannerCenter())
            .environment(\.threadChatContext, context)
            .environment(\.avatarStyling, styling)
            .environment(\.profilePhotoImageProvider, DeveloperAvatarPhotoProvider())
            .environment(\.attachmentImageProvider, DeveloperAttachmentPhotos())
            .preferredColorScheme(.dark)
            .task {
                styling.update(CoupleAvatarDecorations(
                    own: DeveloperAvatarFixture.decoration(for: "own", default: .none),
                    partner: DeveloperAvatarFixture.decoration(for: "partner", default: .none)
                ))
                let owner = DeveloperWhoWroteFixture.me
                let cache = InMemoryThreadChatCache()
                await cache.saveSummaries(summaries, ownerUserID: owner)
                let model = ThreadChatSummaries(service: ThreadChatService(
                    gateway: DeveloperWhoWroteGateway(), cache: cache,
                    pendingOperationStore: InMemoryPendingSyncOperationRepository()
                ))
                context = ThreadChatContext(
                    coupleID: DeveloperScenarioFixture.coupleID,
                    participants: DeveloperWhoWroteFixture.participants, summaries: model
                )
                await model.observe(ownerUserID: owner, coupleID: DeveloperScenarioFixture.coupleID)
            }
    }
}

private struct DeveloperWhoWroteChats: View {
    @State private var model = DailyChallengeViewModel(service: PreviewDailyChallengeService())

    var body: some View {
        NavigationStack {
            DailyChallengeScreen(
                viewModel: model, conversations: DeveloperWhoWroteFixture.conversations,
                storyPeople: DeveloperWhoWroteFixture.people
            )
        }
        .task {
            await model.configure(participants: DeveloperWhoWroteFixture.participants)
            let questions = DeveloperWhoWroteFixture.questions
            model.snapshot = DailyChallengeSnapshot(
                currentUserID: DeveloperWhoWroteFixture.me, coupleDayID: model.snapshot.coupleDayID,
                questions: questions, refreshedAt: .now, anchorTimeZoneID: model.snapshot.anchorTimeZoneID
            )
            model.applyThreadSummaries([
                DeveloperWhoWroteFixture.summary(
                    .question(questions[0].questionID), from: DeveloperWhoWroteFixture.me,
                    "Den må vi høre på i bilen neste gang vi kjører til hytta"
                ),
                DeveloperWhoWroteFixture.summary(
                    .question(questions[1].questionID), from: DeveloperWhoWroteFixture.partner,
                    "Denne gangen koker jeg vannet", opened: true
                ),
            ])
        }
    }
}

private struct DeveloperWhoWroteSearch: View {
    @State private var model = SearchViewModel()
    @State private var stories = DeveloperAvatarFixture.storyDependencies(.noStory).viewModel

    var body: some View {
        SearchScreen(
            viewModel: model, people: DeveloperWhoWroteFixture.people, stories: stories,
            onSelect: { _ in }, onClose: {}
        )
        .task { await model.begin(query: "vannet", source: .init(load: { _ in Self.content })) }
    }

    private static let content = SearchLocalContent(memories: DeveloperMemoryGalleryFixture.records(), chats: [
        SearchChat(summary: DeveloperWhoWroteFixture.memorySummary, messages: [
            DeveloperWhoWroteFixture.message(
                0, from: DeveloperWhoWroteFixture.me, "Skal vi gå rundt vannet på søndag?"
            ),
            DeveloperWhoWroteFixture.message(
                1, from: DeveloperWhoWroteFixture.partner, "Den lille kafeen nede ved vannet"
            ),
        ]),
    ])
}

private struct DeveloperWhoWroteDrawing: View {
    private static let json = """
    {"kind":"widget_drawing","target_id":"3a0e0000-0000-4000-8000-000000000002","created_at":0,\
    "summary":{"author_user_id":"\(DeveloperWhoWroteFixture.me.uuidString)","occurred_at":788200000}}
    """

    var body: some View {
        if let favorite = try? JSONDecoder().decode(FavoriteSummary.self, from: Data(Self.json.utf8)) {
            FavoriteDrawingPreview(favorite: favorite, people: DeveloperWhoWroteFixture.people)
        }
    }
}

private struct DeveloperWhoWroteQuotes: View {
    @State private var viewModel: ThreadChatViewModel?

    var body: some View {
        NavigationStack {
            if let viewModel {
                ThreadChatView(viewModel: viewModel, participants: DeveloperWhoWroteFixture.participants)
            }
        }
        .task {
            let owner = DeveloperWhoWroteFixture.me
            let cache = InMemoryThreadChatCache()
            await cache.saveSummaries([DeveloperWhoWroteFixture.coupleSummary], ownerUserID: owner)
            await cache.saveMessages(
                DeveloperWhoWroteFixture.messages, ownerUserID: owner, subjectID: ThreadChatSubject.couple.id
            )
            let model = ThreadChatViewModel(
                subject: .couple, coupleID: DeveloperScenarioFixture.coupleID,
                participants: DeveloperWhoWroteFixture.participants,
                service: ThreadChatService(
                    gateway: DeveloperWhoWroteGateway(), cache: cache,
                    pendingOperationStore: InMemoryPendingSyncOperationRepository()
                )
            )
            await model.prepare()
            model.setReplyTarget(DeveloperWhoWroteFixture.messages[0])
            viewModel = model
        }
    }
}

/// A server that has nothing newer than what the scenario put on the phone.
private actor DeveloperWhoWroteGateway: ThreadChatGateway {
    func loadThreadSummaryPage(after _: ThreadSummaryCursor?) throws -> ThreadSummaryPage {
        throw ThreadChatServiceError.unavailable
    }

    func loadMessages(
        threadID _: UUID, subjectID _: UUID, before _: ThreadChatMessageCursor?
    ) throws -> ThreadChatMessagePage {
        throw ThreadChatServiceError.unavailable
    }

    func createThreadWithMessage(
        _: CreateChatThreadPayload, mediaAssetIDs _: [UUID], operation _: SyncClientOperation
    ) throws -> ThreadChatMessageResponse {
        throw ThreadChatServiceError.unavailable
    }

    func sendMessage(
        threadID _: UUID, payload _: SendChatMessagePayload, mediaAssetIDs _: [UUID], operation _: SyncClientOperation
    ) throws -> ThreadChatMessageResponse {
        throw ThreadChatServiceError.unavailable
    }
}
#endif
