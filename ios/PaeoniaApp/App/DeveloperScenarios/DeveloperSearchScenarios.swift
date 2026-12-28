#if DEBUG
import SwiftUI

/// Search over things a couple might half remember, with one search typed in.
nonisolated extension DeveloperScenario {
    static let search: [DeveloperScenario] = [
        searchKnown, searchVague, searchSeason, searchNothing, searchReading, searchOpensMessage,
        searchOpening, searchPhotos,
    ]

    static let searchPhotos = DeveloperScenario(
        "search-photos", "Search · what a photo shows", "Photos nobody wrote anything about", .questions
    ) { _ in DeveloperSearchHost(query: "mountain by the water", content: DeveloperSearchPhotos.content) }

    static let searchOpening = DeveloperScenario(
        "search-opening", "Search · opening", "The sheet, a second and a half after launch", .questions
    ) { _ in DeveloperSearchOpening() }

    static let searchKnown = DeveloperScenario(
        "search-known", "Search · a word, misspelled", "The best matches above the rest by kind", .questions
    ) { _ in DeveloperSearchHost(query: "resturant") }

    static let searchVague = DeveloperScenario(
        "search-vague", "Search · a vague memory", "Close matches, in the other language too", .questions
    ) { _ in DeveloperSearchHost(query: "looking for an apartment") }

    static let searchSeason = DeveloperScenario(
        "search-season", "Search · by time and kind", "Photos from last summer", .questions
    ) { _ in DeveloperSearchHost(query: "photos from last summer") }

    static let searchNothing = DeveloperScenario(
        "search-nothing", "Search · nothing found", "A word nobody wrote, with some history missing", .questions
    ) { _ in DeveloperSearchHost(query: "xylograph", historyIsPartial: true) }

    static let searchReading = DeveloperScenario(
        "search-reading", "Search · older history on its way", "Matches while older pages still load", .questions
    ) { _ in DeveloperSearchHost(query: "dinner", keepsReading: true) }

    static let searchOpensMessage = DeveloperScenario(
        "search-opens-message", "Search · to an old message",
        "Tap a match to open a long chat at that message, read back from a slow server", .localFlows
    ) { _ in DeveloperSearchHost(query: "photos from bergen", content: DeveloperSearchFixture.longChat) }
}

@MainActor
private enum DeveloperSearchFixture {
    static let me = DeveloperScenarioFixture.currentUserID
    static let partner = DeveloperScenarioFixture.partnerUserID
    static let names = SearchNames(ownerUserID: me, own: ["Alex"], partner: ["Robin"])
    static let people = StoryPeople(
        currentUserID: me, currentName: "Alex", currentPhotoAssetID: DeveloperAvatarFixture.ownPhoto,
        partnerUserID: partner, partnerName: "Robin", partnerPhotoAssetID: DeveloperAvatarFixture.partnerPhoto
    )

    static let longChat = SearchLocalContent(
        people: names,
        chats: [SearchChat(
            summary: DeveloperChatHistoryFixture.summary, messages: DeveloperChatHistoryFixture.messages
        )]
    )

    private struct Line {
        let sender: UUID
        let days: Int
        let body: String

        init(_ sender: UUID, _ days: Int, _ body: String) {
            self.sender = sender
            self.days = days
            self.body = body
        }
    }

    private static let lines = [
        Line(partner, 2, "Can you book the restaurant for Friday?"),
        Line(me, 2, "Done, table for two at seven"),
        Line(partner, 9, "Dinner at mine? I make the lentil thing"),
        Line(me, 21, "The restaurant by the canal had the best bread"),
        Line(partner, 34, "Såg en leilighet i dag, liten men med balkong"),
        Line(me, 34, "Send me the listing!"),
        Line(partner, 60, "The dinner with your parents went so well"),
        Line(me, 95, "Missed the last train again"),
        Line(partner, 160, "My phone fell in the lake but it still works"),
        Line(me, 200, "I put the spare key under the blue pot"),
    ]

    static func content(historyIsPartial: Bool) -> SearchLocalContent {
        let threadID = DeveloperChatHistoryFixture.threadID
        let messages = lines.reversed().map { line in
            ThreadChatMessage(
                id: UUID(), threadID: threadID, subjectID: ThreadChatSubject.couple.id, senderUserID: line.sender,
                body: line.body, createdAt: .now.addingTimeInterval(-Double(line.days) * 86_400 + 60),
                clientOperationID: nil, delivery: .sent
            )
        }
        let newest = messages[messages.count - 1]
        let summary = ThreadChatSummary(
            threadID: threadID, coupleID: DeveloperScenarioFixture.coupleID, subject: .couple,
            createdAt: messages[0].createdAt, updatedAt: newest.createdAt, lastMessageID: newest.id,
            lastMessageAt: newest.createdAt, lastMessageSenderUserID: newest.senderUserID,
            lastMessageBody: newest.body
        )
        return SearchLocalContent(
            people: names, memories: DeveloperMemoryGalleryFixture.records(),
            chats: [SearchChat(summary: summary, messages: messages)], historyIsPartial: historyIsPartial
        )
    }
}

/// Photos sent without a word, with what the recogniser says about them on an iPhone. It does not run in
/// the simulator.
private nonisolated struct DeveloperSearchPhotos: MemoryMediaImageProviding {
    private struct Photo {
        let id = UUID()
        let name: String
        let days: Int
        let contents: PhotoContents
    }

    private static let photos = [
        Photo(name: "oslo-cafe", days: 12, contents: .init(things: ["tableware", "cup", "table", "book"])),
        Photo(name: "tromso-aurora", days: 48, contents: .init(things: ["sky", "aurora", "snow", "night_sky"])),
        Photo(name: "guess-harbor", days: 130, contents: .init(
            things: ["outdoor", "blue_sky", "lake", "dock", "mountain", "boat", "harbour"]
        )),
        Photo(name: "guess-lake", days: 171, contents: .init(things: ["lake", "outdoor", "mountain", "evergreen"])),
        Photo(name: "lisbon-tram", days: 240, contents: .init(things: ["railroad", "tramway", "streetcar", "vehicle"])),
        Photo(name: "rome-trastevere", days: 243, contents: .init(things: ["restaurant", "table"], text: "PIZZERIA")),
    ]

    @MainActor static var content: SearchLocalContent {
        var content = DeveloperSearchFixture.content(historyIsPartial: false)
        guard let chat = content.chats.first else { return content }
        let sent = photos.map { photo in
            let id = UUID()
            let context = MediaReadContext(.chat, parentID: id, authorID: DeveloperScenarioFixture.partnerUserID)
            return ThreadChatMessage(
                id: id, threadID: chat.summary.threadID, subjectID: ThreadChatSubject.couple.id,
                senderUserID: DeveloperScenarioFixture.partnerUserID, body: "",
                createdAt: .now.addingTimeInterval(-Double(photo.days) * 86_400), clientOperationID: nil,
                delivery: .sent, attachments: [.init(kind: .photo, mediaAssetID: photo.id, mediaContext: context)]
            )
        }
        content.chats = [SearchChat(
            summary: chat.summary, messages: (chat.messages + sent).sorted { $0.createdAt < $1.createdAt }
        )]
        content.photos = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.contents) })
        return content
    }

    @concurrent
    func imageData(for mediaAssetID: UUID?, context: MediaReadContext) async -> Data? {
        guard let photo = Self.photos.first(where: { $0.id == mediaAssetID }) else {
            return await DeveloperAttachmentPhotos().imageData(for: mediaAssetID, context: context)
        }
        return Bundle.main.url(forResource: "scenario-memory-\(photo.name)", withExtension: "jpg")
            .flatMap { try? Data(contentsOf: $0) }
    }
}

private struct DeveloperSearchHost: View {
    let query: String
    var historyIsPartial = false
    var keepsReading = false
    var content: SearchLocalContent?
    @State private var model = SearchViewModel()
    @State private var stories = DeveloperAvatarFixture.storyDependencies(.noStory).viewModel
    @State private var bridge = ThreadChatContext.ActionBridge()
    @State private var chat: OpenedChat?

    /// Presented as an item, because a cover shown by a flag can open before it has the chat, and stay black.
    private struct OpenedChat: Identifiable {
        let id = UUID()
        let model: ThreadChatViewModel
    }

    var body: some View {
        SearchScreen(
            viewModel: model, people: DeveloperSearchFixture.people, stories: stories,
            onSelect: open, onClose: {}
        )
        .fullScreenCover(item: $chat) { opened in
            NavigationStack {
                ThreadChatView(
                    viewModel: opened.model, participants: DeveloperCallFixture.participants, onClose: { chat = nil }
                )
            }
        }
        .environment(PaeoniaBannerCenter())
        .environment(\.threadChatContext, ThreadChatContext(
            coupleID: DeveloperScenarioFixture.coupleID, participants: DeveloperCallFixture.participants,
            actionBridge: bridge
        ))
        .environment(\.profilePhotoImageProvider, DeveloperAvatarPhotoProvider())
        .environment(\.attachmentImageProvider, DeveloperSearchPhotos())
        .preferredColorScheme(.dark)
        .task {
            let shown = content ?? DeveloperSearchFixture.content(historyIsPartial: historyIsPartial)
            var source = SearchViewModel.Source(load: { _ in shown })
            if keepsReading { source.readOlder = { _ in AsyncStream { _ in } } }
            await model.begin(query: query, source: source)
        }
    }

    private func open(_ destination: SearchDestination) {
        guard case let .message(subject, id) = destination else { return }
        bridge.landings.ask(for: .message(id), in: subject)
        Task { chat = OpenedChat(model: await DeveloperChatHistoryFixture.makeViewModel()) }
    }
}

private struct DeveloperSearchOpening: View {
    @State private var isPresented = false
    @State private var model = SearchViewModel()
    @State private var stories = DeveloperAvatarFixture.storyDependencies(.noStory).viewModel

    var body: some View {
        Color.paeoniaBackgroundPrimary.ignoresSafeArea()
            .sheet(isPresented: $isPresented) {
                SearchScreen(
                    viewModel: model, people: DeveloperSearchFixture.people, stories: stories,
                    onSelect: { _ in }, onClose: { isPresented = false }
                )
                .presentationDetents([.large])
            }
            .environment(PaeoniaBannerCenter())
            .preferredColorScheme(.dark)
            .task {
                await model.begin(source: .init(load: { _ in DeveloperSearchFixture.content(historyIsPartial: false) }))
                try? await Task.sleep(for: .seconds(1.5))
                isPresented = true
            }
    }
}
#endif
