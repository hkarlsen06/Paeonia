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
                loadContent: { await localSearchContent() },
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
        Task { await search.begin(query: term, loadContent: { await localSearchContent() }) }
    }

    /// Everything Search looks through, as the phone holds it. Memories are read from the store,
    /// because the Memories tab loads its list only when it is first opened.
    private func localSearchContent() async -> SearchLocalContent {
        guard let userID = identity.currentUserID else { return SearchLocalContent() }
        let records = (try? await memoriesViewModel.memoryService.loadCachedMemories(
            ownerUserID: userID,
            includeHidden: false
        )) ?? []
        let loader = SearchLocalContentLoader(
            chatService: models.dailyChallenge.chatService,
            snapshotCache: models.dailyChallenge.snapshotCache
        )
        return await loader.load(
            ownerUserID: userID,
            coupleID: identity.coupleID,
            memories: MemoryTimeline.grouped(records).flatMap(\.memories),
            stories: storiesViewModel.stories
        )
    }

    /// Closes the sheet and opens the match. The sheet opens a story itself, over the results.
    private func openSearchResult(_ destination: SearchDestination) {
        isSearchPresented = false
        switch destination {
        case let .memory(id):
            selection.wrappedValue = .memories
            memoriesPath = [MemoriesDestination(memoryID: id)]
        case let .memoryComments(id):
            // The memory's comments and the story's replies open the way a push about them does.
            deepLink.wrappedValue = .memory(memoryID: id, showsComments: true)
        case let .storyReplies(id):
            deepLink.wrappedValue = .story(storyID: id, showsReplies: true)
        case let .question(id):
            startOpeningDailyChat(questionID: id)
        case let .storyChain(id):
            Task { await openStoryChainStory(id) }
        case .story, .widgetDrawing:
            break
        case let .drawAndGuessRound(id):
            Task { await openGameScreen(.drawAndGuessHistoryDetail(id)) }
        case let .exquisiteCorpseFigure(id):
            Task { await openGameScreen(.exquisiteCorpseHistoryDetail(id)) }
        }
    }

    private func openStoryChainStory(_ id: UUID) async {
        await openGameScreen(.storyChainHistoryDetail(id))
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
