import SwiftUI

/// Search over the couple's content: the sheet, and where each kind of match opens.
extension MainTabView {
    /// The Search sheet. It clears its copy of the phone's content when it closes.
    func presentingSearch(on content: some View) -> some View {
        content.sheet(isPresented: $isSearchPresented, onDismiss: { models.search.end() }) {
            SearchScreen(
                viewModel: models.search,
                people: storyPeople,
                stories: storiesViewModel,
                onSelect: openSearchResult,
                onClose: { isSearchPresented = false }
            )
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
        let source = SearchViewModel.Source(
            load: { older in await searchContent(older: older) },
            readOlder: { await olderHistory() }
        )
        Task { await search.begin(query: term, source: source) }
    }

    private var searchLoader: SearchLocalContentLoader {
        SearchLocalContentLoader(
            chatService: models.dailyChallenge.chatService,
            snapshotCache: models.dailyChallenge.snapshotCache
        )
    }

    /// Reads what comes before the phone's own copies. It is not told what is searched for.
    private func olderHistory() async -> AsyncStream<OlderHistory>? {
        guard let userID = identity.currentUserID, let coupleID = identity.coupleID,
              let reader = OlderHistoryReader.live() else { return nil }
        return reader.read(from: await searchLoader.olderHistoryStart(ownerUserID: userID, coupleID: coupleID))
    }

    /// Everything Search looks through: what the phone holds, and the older history read so far.
    /// Memories are read from the store, because the Memories tab loads its list only when it is
    /// first opened.
    private func searchContent(older: OlderHistory) async -> SearchLocalContent {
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
            older: older
        )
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
        case let .message(subject, id):
            openChat(subject, at: .message(id))
        case let .letter(id):
            Task {
                await mailViewModel.loadOlder(through: id)
                deepLink.wrappedValue = .mail(letterID: id)
            }
        case .dates:
            deepLink.wrappedValue = .dates
        case .storyChain, .drawAndGuessRound, .exquisiteCorpseFigure, .story, .widgetDrawing:
            openGame(destination)
        }
    }

    private func openGame(_ destination: SearchDestination) {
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
        action: @escaping () -> Void
    ) -> some View {
        toolbar {
            ToolbarItem(placement: placement) {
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
