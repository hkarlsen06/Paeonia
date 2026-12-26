import SwiftUI

/// Search over what the couple shared. It opens as a sheet from any tab and lists the best matches
/// first, then the rest by kind. A tap closes the sheet and opens the match, except a story, which opens
/// over the sheet.
struct SearchScreen: View {
    @Bindable var viewModel: SearchViewModel
    let people: StoryPeople
    let stories: StoriesViewModel
    let onSelect: (SearchDestination) -> Void
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isSearchFocused: Bool
    @State private var expanded = Set<SearchResults.Heading>()
    @State private var storyViewer: StoryViewerContent?
    /// The starred items, shown before anything is typed.
    @State private var starred = SavedFavoritesViewModel.live()
    @State private var drawingPreview: FavoriteSummary?

    var body: some View {
        NavigationStack {
            List {
                if viewModel.phase == .idle {
                    starredSection
                }
                ForEach(viewModel.results.sections) { section(of: $0) }
                searchingProgress
                if viewModel.phase == .finished, !viewModel.results.isEmpty, !viewModel.isReadingOlder,
                   viewModel.historyIsPartial {
                    partialHistoryNote
                }
            }
            .paeoniaGroupedList()
            .overlay { emptyOverlay }
            .closesOnSwipeRight(perform: onClose)
            .searchable(
                text: $viewModel.query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text(.searchPrompt)
            )
            .searchFocused($isSearchFocused)
            .navigationTitle(Text(.searchTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PaeoniaToolbarClose(action: onClose)
                }
            }
        }
        .presentationBackground(.paeoniaBackgroundPrimary)
        .fullScreenCover(item: $storyViewer) { content in
            StoryViewer(content: content, people: people, viewModel: stories)
                .analyticsScreen("story_viewer")
        }
        .sheet(item: $drawingPreview) { favorite in
            FavoriteDrawingPreview(favorite: favorite, people: people)
        }
        // Somebody back from a wrong match sees the matches, not the keyboard over them.
        .task { isSearchFocused = viewModel.query.isEmpty }
        .task(id: starred.refreshKey) { await starred.load() }
        .task(id: people.currentUserID) {
            await viewModel.observeContentChanges(ownerUserID: people.currentUserID)
        }
        .onChange(of: stories.stories) {
            Task { await viewModel.refreshContent() }
        }
    }

    @ViewBuilder
    private var searchingProgress: some View {
        if viewModel.isReadingOlder, !viewModel.results.isEmpty {
            readingOlder
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        }
    }

    private var readingOlder: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            ProgressView()
                .tint(.paeoniaAccentPrimary)
            Text(.searchReadingOlder)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Results

    private func section(of section: SearchResults.Section) -> some View {
        let all = section.results
        let isExpanded = expanded.contains(section.heading)
        let shown = isExpanded ? all : Array(all.prefix(section.collapsedCount))
        return Section {
            ForEach(shown) { result in
                Button { select(result) } label: {
                    SearchResultRow(result: result, people: people)
                }
                .listRowBackground(Color.paeoniaSurfacePrimary)
            }
            if all.count > section.collapsedCount {
                Button {
                    withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
                        if isExpanded { expanded.remove(section.heading) } else { expanded.insert(section.heading) }
                    }
                } label: {
                    Text(toggleTitle(isExpanded: isExpanded, count: all.count))
                        .monospacedDigit()
                        .foregroundStyle(.paeoniaAccentPrimary)
                }
                .listRowBackground(Color.paeoniaSurfacePrimary)
            }
        } header: {
            Text(section.heading.title)
        }
    }

    private func toggleTitle(isExpanded: Bool, count: Int) -> LocalizedStringResource {
        isExpanded ? .searchSectionShowFewer : .searchSectionShowAll(count.formatted())
    }

    private func select(_ result: SearchResult) {
        PaeoniaHaptics.selection()
        switch result.destination {
        case let .story(id):
            openStory(id)
        case let .widgetDrawing(id):
            drawingPreview = starred.summary(for: .widgetDrawing(id))
        default:
            viewModel.keepForReturn()
            onSelect(result.destination)
        }
    }

    private func openStory(_ id: UUID) {
        guard let index = stories.stories.firstIndex(where: { $0.id == id }) else { return }
        storyViewer = StoryViewerContent(stories: stories.stories, startIndex: index, mode: .archive)
    }

    // MARK: - Starred

    private var starredResults: [SearchResult] {
        starred.results(people: people)
    }

    /// What this person starred, before anything is typed. It uses the rows of a search.
    @ViewBuilder
    private var starredSection: some View {
        let results = starredResults
        if !results.isEmpty {
            Section {
                ForEach(results) { result in
                    Button { select(result) } label: {
                        SearchResultRow(result: result, people: people)
                    }
                    .listRowBackground(Color.paeoniaSurfacePrimary)
                    .task {
                        if result.id == results.last?.id { await starred.loadMore() }
                    }
                }
                if let failure = starred.loadMoreFailure {
                    PaeoniaLoadFailureView(failure: failure, offlineMessage: .commonLoadOfflineMessage) {
                        Button {
                            Task { await starred.loadMore() }
                        } label: {
                            Text(.commonTryAgain)
                        }
                        .buttonStyle(PaeoniaSecondaryButtonStyle())
                    }
                } else if starred.isLoadingMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }
            } header: {
                Text(.favoritesSectionTitle)
            }
        }
    }

    // MARK: - Empty states

    @ViewBuilder
    private var emptyOverlay: some View {
        if viewModel.results.isEmpty && (viewModel.phase != .idle || starredResults.isEmpty) {
            ScrollView {
                placeholder.padding(.vertical, PaeoniaSpacing.space16)
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.paeoniaOpticalCenter, for: .alignment)
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        switch viewModel.phase {
        case .idle where starred.phase == .loading || starred.phase == .idle:
            loading
        case .idle:
            if case let .failed(failure) = starred.phase {
                PaeoniaLoadFailureView(failure: failure, offlineMessage: .commonLoadOfflineMessage) {
                    Button {
                        Task { await starred.load() }
                    } label: {
                        Text(.commonTryAgain)
                    }
                    .buttonStyle(PaeoniaSecondaryButtonStyle())
                    .accessibilityIdentifier("search.retryStarred")
                }
                .contentMargins(for: .container, edges: .horizontal)
            } else {
                PaeoniaEmptyStateView(
                    title: .favoritesSectionTitle,
                    message: .favoritesEmptyMessage,
                    systemImage: "star"
                )
                .contentMargins(for: .container, edges: .horizontal)
            }
        case .searching:
            loading
        case .finished where viewModel.isReadingOlder:
            PaeoniaLoadingState { readingOlder.frame(maxWidth: .infinity) }
        case .finished:
            PaeoniaEmptyStateView(
                title: .searchEmptyTitle,
                message: viewModel.historyIsPartial ? .searchEmptyPartialMessage : .searchEmptyMessage,
                systemImage: "magnifyingglass"
            )
            .contentMargins(for: .container, edges: .horizontal)
        }
    }

    private var loading: some View {
        PaeoniaLoadingState {
            ProgressView()
                .tint(.paeoniaAccentPrimary)
                .frame(maxWidth: .infinity)
        }
    }

    /// Says that some older chats, answers and Story Chain stories could not be read, so the list
    /// may be missing some.
    private var partialHistoryNote: some View {
        Text(.searchPartialHistory)
            .font(.footnote)
            .foregroundStyle(.paeoniaTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("search.partialHistory")
    }
}

private extension SearchResults.Heading {
    var title: LocalizedStringResource {
        switch self {
        case .best: .searchSectionBest
        case .close: .searchSectionClose
        case let .kind(kind): kind.title
        }
    }
}

private extension SearchResultKind {
    var title: LocalizedStringResource {
        switch self {
        case .memory: .searchSectionMemories
        case .question: .searchSectionQuestions
        case .answer: .searchSectionAnswers
        case .message: .searchSectionMessages
        case .story: .searchSectionStories
        case .storyChain: .searchSectionStoryChain
        case .letter: .searchSectionLetters
        case .date: .searchSectionDates
        case .drawing: .favoritesRowDrawing
        case .round: .gamesDrawAndGuessName
        case .creature: .exquisiteCorpseName
        }
    }
}
