import SwiftUI

/// Search over the couple's content: the sheet, and where each kind of match opens.
extension MainTabView {
    /// The Search sheet. It clears its copy of the phone's content when it closes.
    func presentingSearch(on content: some View) -> some View {
        content.sheet(isPresented: $isSearchPresented, onDismiss: { models.search.end() }) {
            let rounds = gamesViewModel.guessMySpot.history
            SearchScreen(
                viewModel: models.search,
                people: storyPeople,
                stories: storiesViewModel,
                onSelect: openSearchResult,
                onClose: { isSearchPresented = false }
            )
            // A round guessed or deleted meanwhile comes and goes as on the map, while the tab under Search
            // follows the game. Over another tab, the next opening reads it.
            .task { await rounds.follow() }
            .onChange(of: rounds.rounds) { Task { await models.search.refreshContent() } }
            .analyticsScreen("search")
            .presentationDetents([.large])
            .environment(bannerCenter)
            .paeoniaBanner(bannerCenter)
        }
    }

    func openSearch() {
        openSearch(term: "")
    }

    /// `term` is typed in for Siri's in-app search.
    func openSearch(term: String) {
        isSearchPresented = true
        let search = models.search
        let photos = PhotoContentsReader()
        // Until it has a value, everything from a private topic stays out of Search.
        var topics = TopicsCheck.pending
        let source = SearchViewModel.Source(
            load: { older in await searchContent(older: older, topics: topics) },
            archived: { await archivedHistory() },
            catchUp: {
                let rounds = gamesViewModel.guessMySpot.history
                async let loadsRounds: Void = rounds.load()
                topics = await checkTopics()
                await loadsRounds
                return topicsViewModel.hasPrivateTopicsConsent || !rounds.rounds.isEmpty
            },
            readOlder: { await olderHistory($0, topics: topics) },
            readPhotos: { await readPhotos($0, using: photos) }
        )
        Task { await search.begin(query: term, source: source) }
    }

    private var searchLoader: SearchLocalContentLoader {
        SearchLocalContentLoader(
            chatService: models.dailyChallenge.chatService,
            snapshotCache: models.dailyChallenge.snapshotCache
        )
    }

    /// Asks the server which topics there are and whether this person still says yes to the private ones.
    private func checkTopics() async -> TopicsCheck {
        let answered = await topicsViewModel.checkOverviewForSearch()
        if topicsViewModel.hasPrivateTopicsConsent, let userID = identity.currentUserID,
           let coupleID = identity.coupleID {
            await HistoryArchive.shared.expectPrivateTopics(of: .init(userID: userID, coupleID: coupleID))
        }
        return answered ? .answered : .failed
    }

    /// What earlier searches read of what comes before the phone's own copies.
    private func archivedHistory() async -> OlderHistory {
        guard let userID = identity.currentUserID, let coupleID = identity.coupleID else { return .none }
        return await OlderHistoryReader.archived(
            from: searchLoader.olderHistoryStart(ownerUserID: userID, coupleID: coupleID)
        )
    }

    /// Reads what the server has before the phone's own copies, and what changed in the chats. It is not
    /// told what is searched for.
    private func olderHistory(_ part: OlderHistoryPart, topics: TopicsCheck) async -> AsyncStream<OlderHistory>? {
        let purgeCount = await HistoryArchive.shared.purgeCount()
        let loader = searchLoader
        guard let userID = identity.currentUserID, let coupleID = identity.coupleID,
              let reader = OlderHistoryReader.live(readAgain: { try await loader.readAgain($0, ownerUserID: userID) })
        else { return nil }
        return reader.read(
            part, from: await loader.olderHistoryStart(ownerUserID: userID, coupleID: coupleID, topics: topics),
            unlessPurgedSince: purgeCount
        )
    }

    /// Has the phone recognise what is in the couple's photos. It is not told what is searched for.
    private func readPhotos(_ photos: [CouplePhoto], using reader: PhotoContentsReader) async -> AsyncStream<Void> {
        let purgeCount = await HistoryArchive.shared.purgeCount()
        guard let userID = identity.currentUserID, let coupleID = identity.coupleID else {
            return AsyncStream { $0.finish() }
        }
        return reader.read(
            photos, of: .init(userID: userID, coupleID: coupleID), unlessPurgedSince: purgeCount
        )
    }

    /// Everything Search looks through: what the phone holds, and the older history read so far.
    /// Memories are read from the store, because the Memories tab loads its list only when it is
    /// first opened.
    private func searchContent(older: OlderHistory, topics: TopicsCheck) async -> SearchLocalContent {
        guard let userID = identity.currentUserID else { return SearchLocalContent() }
        let records = (try? await memoriesViewModel.memoryService.loadCachedMemories(
            ownerUserID: userID,
            includeHidden: false
        )) ?? []
        let names = SearchNames(
            own: [identity.currentDisplayName].compactMap(\.self),
            partner: [identity.partnerName?.display, identity.partnerName?.sharedName].compactMap(\.self)
        )
        return await searchLoader.load(
            ownerUserID: userID,
            coupleID: identity.coupleID,
            names: names,
            memories: MemoryTimeline.grouped(records).flatMap(\.memories),
            stories: storiesViewModel.stories,
            rounds: gamesViewModel.guessMySpot.history.rounds,
            older: older,
            topics: topics,
            photos: await recognisedPhotos(ownerUserID: userID)
        )
    }

    private func recognisedPhotos(ownerUserID: UUID) async -> [UUID: PhotoContents] {
        guard let coupleID = identity.coupleID else { return [:] }
        return await HistoryArchive.shared.photos(of: .init(userID: ownerUserID, coupleID: coupleID))
    }

    /// Closes the sheet and opens the match. The sheet opens a story itself, over the results.
    private func openSearchResult(_ destination: SearchDestination) {
        isSearchPresented = false
        switch destination {
        case let .memory(id):
            selection.wrappedValue = .memories
            memoriesPath = [MemoriesDestination(memoryID: id)]
        case let .question(id):
            openChat(.question(id))
        case let .answer(question, answer):
            openChat(.question(question), at: .answer(answer))
        case let .topic(key):
            selection.wrappedValue = .questions
            questionsPath = []
            openTopic(key)
        case let .message(subject, id):
            openChat(subject, at: .message(id))
        case let .letter(id):
            Task {
                await mailViewModel.loadOlder(through: id)
                deepLink.wrappedValue = .mail(letterID: id)
            }
        case .dates:
            deepLink.wrappedValue = .dates
        case .guessMySpotRound, .storyChain, .drawAndGuessRound, .exquisiteCorpseFigure, .story, .widgetDrawing:
            openGame(destination)
        }
    }

    private func openGame(_ destination: SearchDestination) {
        // On the Memories tab, where the map opens it too.
        if case let .guessMySpotRound(id) = destination {
            selection.wrappedValue = .memories
            memoriesPath = [MemoriesDestination(roundID: id)]
            return
        }
        let screen: GamesDestination? = switch destination {
        case let .storyChain(id): .storyChainHistoryDetail(id)
        case let .drawAndGuessRound(id): .drawAndGuessHistoryDetail(id)
        case let .exquisiteCorpseFigure(id): .exquisiteCorpseHistoryDetail(id)
        default: nil
        }
        if let screen { Task { await openGameScreen(screen) } }
    }

    /// Opens the chat and scrolls it to `target`. A memory's comments and a story's replies open the
    /// way a push about them does.
    private func openChat(_ subject: ThreadChatSubject, at target: ThreadChatItemID? = nil) {
        if let target { models.threadChatBridge.landings.ask(for: target, in: subject) }
        switch subject {
        case let .question(id): startOpeningDailyChat(questionID: id)
        case let .memory(id): deepLink.wrappedValue = .memory(memoryID: id, showsComments: true)
        case let .story(id): deepLink.wrappedValue = .story(storyID: id, showsReplies: true)
        case let .game(game): openGameChat(kind: game.kind)
        case .couple: showCoupleChat()
        }
    }

    private func openGameScreen(_ destination: GamesDestination) async {
        selection.wrappedValue = .games
        gamesViewModel.configure(participants: gamesParticipants)
        await gamesViewModel.load()
        gamesViewModel.open(destination)
    }
}

extension View {
    /// A magnifying glass in the navigation bar that opens Search. Every tab's first screen has one.
    func searchToolbarButton(
        placement: ToolbarItemPlacement = .topBarLeading,
        needsWidth: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        modifier(SearchToolbarButton(placement: placement, needsWidth: needsWidth, action: action))
    }
}

private struct SearchToolbarButton: ViewModifier {
    let placement: ToolbarItemPlacement
    /// Leaves the button out where the window is as narrow as a phone.
    let needsWidth: Bool
    let action: () -> Void
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var barRoom = PaeoniaBarRoom.allButtons

    /// The leading side has room when the trailing side is too narrow for three buttons.
    private var placementWithRoom: ToolbarItemPlacement {
        needsWidth && barRoom == .twoButtons ? .topBarLeading : placement
    }

    func body(content: Content) -> some View {
        content
            .onBarRoomChange { barRoom = $0 }
            .toolbar {
                if !needsWidth || horizontalSizeClass == .regular {
                    ToolbarItem(placement: placementWithRoom) {
                        Button(action: action) {
                            Image(systemName: "magnifyingglass")
                        }
                        .tint(.paeoniaTextPrimary)
                        .accessibilityLabel(Text(.searchTitle))
                        .keyboardShortcut("f", modifiers: .command)
                    }
                }
            }
    }
}
