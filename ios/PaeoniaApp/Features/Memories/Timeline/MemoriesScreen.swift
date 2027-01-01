import AppIntents
import SwiftUI

/// The Memories tab: a calm timeline of the couple's saved moments, newest first. Each
/// memory opens its full detail; the toolbar's plus opens the new-memory form. The list
/// is local-first, so cached memories show immediately and the partner's changes
/// arrive live. The tab bar loads the view model, since the Questions tab lists the
/// memory chats too. Recoverable errors route into the shared banner.
struct MemoriesScreen: View {
    let currentUserID: UUID?
    /// The couple's stories, shown as a row that opens the Stories archive. Nil hides it.
    let stories: StoriesViewModel?
    let storyPeople: StoryPeople
    /// Guess my spot's guessed rounds, which "Our places" shows next to the memories.
    let gameRounds: GuessMySpotHistoryViewModel?
    /// Opens the memory that a form here just saved, and returns whether it did.
    let openSavedMemory: (UUID) -> Bool

    @State private var viewModel: MemoriesViewModel
    @State private var isCreating = false
    /// The new-memory form asks first about a photo from the camera button that can't be opened.
    @State private var offersCameraCopy = false
    @State private var isCameraRequested = false
    @State private var isKeepingPhoto = false
    @State private var isShowingStories = false
    @State private var isShowingMap = false
    /// Hides the tabs before the map is pushed, where they share its bar. Hidden from the map
    /// instead, they leave once it is open, its title jumps up into their place, and they come
    /// back only after it has closed. Chats does the same.
    @State private var isOpeningMap = false
    @State private var barRoom = PaeoniaBarRoom.allButtons
    /// How many memories the timeline builds. More come in near the end.
    @State private var memoryLimit = PaeoniaPageLimit()
    /// The memory that was just saved, until the timeline has scrolled to its card.
    @State private var savedMemoryID: UUID?
    /// A memory's screen zooms out of the card that opened it.
    @Namespace private var memoryZoom
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.callBubbleSource) private var overlay
    @Environment(\.memoryCamera) private var camera

    init(
        currentUserID: UUID?,
        viewModel: MemoriesViewModel? = nil,
        stories: StoriesViewModel? = nil,
        storyPeople: StoryPeople = StoryPeople(currentName: "", partnerName: ""),
        gameRounds: GuessMySpotHistoryViewModel? = nil,
        openSavedMemory: @escaping (UUID) -> Bool = { _ in false }
    ) {
        self.gameRounds = gameRounds
        self.openSavedMemory = openSavedMemory
        self.currentUserID = currentUserID
        _viewModel = State(initialValue: viewModel ?? MemoriesViewModel())
        self.stories = stories
        self.storyPeople = storyPeople
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .paeoniaTabBackdrop()
            .navigationTitle(Text(.mainTabMemories))
            .toolbar(removing: sharesBarWithTabs ? .title : nil)
            .toolbarVisibility(
                sharesBarWithTabs && (isOpeningMap || isShowingMap) ? .hidden : .automatic, for: .tabBar
            )
            .navigationBarTitleDisplayMode(.inline)
            .onBarRoomChange { barRoom = $0 }
            .toolbar {
                // The map is useful from the first memory: with no places yet it lists
                // the memories with "Add place" buttons.
                if !viewModel.timeline.isEmpty {
                    // Group the map with Search when Add and the avatar share the other end.
                    ToolbarItem(placement: overlay?.toolbarAvatarEdge == .trailing ? .topBarLeading : .topBarTrailing) {
                        Button {
                            openMap()
                        } label: {
                            Image(systemName: "map")
                        }
                        .tint(.paeoniaTextPrimary)
                        .accessibilityLabel(Text(.memoriesMapOpenAccessibility))
                    }
                }
                if !viewModel.hasLoadedOnce || !viewModel.timeline.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        addButton
                    }
                }
                // The draft's button is wide.
                if !viewModel.hasDraft || !sharesBarWithTabs || barRoom == .buttonsAndAvatar { PresenceToolbarItem() }
            }
            .navigationDestination(isPresented: $isShowingStories) {
                if let stories {
                    StoriesArchiveView(viewModel: stories, people: storyPeople)
                        .analyticsScreen("stories_archive")
                }
            }
            .navigationDestination(isPresented: $isShowingMap) {
                MemoriesMapScreen(viewModel: viewModel, currentUserID: currentUserID, gameRounds: gameRounds)
                    // Full screen: the carousel owns the bottom edge. The tabs come back on the way out.
                    .toolbarVisibility(sharesBarWithTabs ? .automatic : .hidden, for: .tabBar)
                    .analyticsScreen("memories_map")
            }
            .navigationDestination(for: MemoriesDestination.self) { destination in
                switch destination.kind {
                case .memory:
                    MemoryDetailView(memoryID: destination.id, currentUserID: currentUserID, viewModel: viewModel)
                        .zoomTransition(
                            destination.id, in: memoryZoom, enabled: destination.zoomsFromCard && !reduceMotion
                        )
                        .analyticsScreen("memory_detail")
                case .guessMySpotRound:
                    if let gameRounds, let round = gameRounds.rounds.first(where: { $0.id == destination.id }) {
                        GuessMySpotRoundDetail(round: round, history: gameRounds, showsClose: false)
                            .analyticsScreen("guess_my_spot_round")
                    }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { viewModel.flushDraft() }
            }
            // `initial` covers a cold launch, where Siri's request is set before this screen exists.
            .onChange(of: viewModel.isNewMemoryRequested, initial: true) { _, isRequested in
                guard isRequested else { return }
                viewModel.isNewMemoryRequested = false
                // The form lies over the timeline, which opens the memory it saves. An edit form over a memory on
                // the map would go with the map, and the words in it.
                if !AppCovers.holdUnsavedWork {
                    isShowingMap = false
                    isShowingStories = false
                }
                openCreate()
            }
            .sheet(isPresented: $isCreating, onDismiss: { viewModel.flushDraft() }) {
                NewMemoryEditor(viewModel: viewModel, offersCameraCopy: offersCameraCopy, onSaved: showSaved)
            }
            .memoryCamera(
                isRequested: $isCameraRequested,
                onCapture: { viewModel.startCameraDraft(photo: $0) },
                onClosed: { isKeepingPhoto = !viewModel.cameraDraft.isEmpty },
                onChooseFromLibrary: openCreate
            )
            .sheet(isPresented: $isKeepingPhoto, onDismiss: { viewModel.keepCameraDraft() }) {
                CameraMemoryEditor(viewModel: viewModel, onSaved: showSaved)
            }
            // New-memory alerts are seen once their memory is on the timeline.
            .task(id: shownMemoryIDs) {
                await DeliveredNotifications.clearMemories(shownMemoryIDs: shownMemoryIDs)
            }
            .onChange(of: viewModel.notice) { _, notice in
                showBanner(for: notice)
            }
    }

    private var addButton: some View {
        Button {
            openCreate()
        } label: {
            if !viewModel.hasDraft {
                Image(systemName: "plus")
            } else if sharesBarWithTabs && barRoom == .twoButtons {
                Image(systemName: "square.and.pencil")
            } else {
                Text(.memoriesDraftResume)
            }
        }
        .tint(.paeoniaTextPrimary)
        .accessibilityLabel(Text(viewModel.hasDraft ? .memoriesDraftResume : .memoriesAddAccessibility))
    }

    /// On iPad the tabs stand in the bar, between the buttons.
    private var sharesBarWithTabs: Bool { horizontalSizeClass == .regular }

    private var shownMemoryIDs: Set<UUID> {
        Set(viewModel.timeline.flatMap(\.memories).map(\.snapshot.memoryID))
    }

    private var content: some View {
        ZStack {
            if !viewModel.hasLoadedOnce, let failure = viewModel.loadFailure {
                PaeoniaScreenScroll {
                    PaeoniaLoadFailureView(failure: failure, offlineMessage: .commonLoadOfflineMessage) {
                        Button { Task { await viewModel.load() } } label: { Text(.commonTryAgain) }
                            .buttonStyle(PaeoniaSecondaryButtonStyle())
                    }
                    .contentMargins(for: .container, edges: .horizontal)
                }
            } else if !viewModel.hasLoadedOnce {
                PaeoniaWindowLayout { wide in
                    PaeoniaLoadingState { MemoryTimelinePlaceholder(wide: wide) }
                }
            } else if viewModel.timeline.isEmpty {
                PaeoniaWindowLayout { wide in emptyState(wide: wide) }
            } else {
                PaeoniaWindowLayout { wide in timeline(wide: wide) }
            }
        }
        // Crossfade the first read, and the first save or last deletion.
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: viewModel.hasLoadedOnce)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: viewModel.timeline.isEmpty)
    }

    private func openMap() {
        guard sharesBarWithTabs else { return isShowingMap = true }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { isOpeningMap = true }
        Task {
            await Task.yield()
            isShowingMap = true
            isOpeningMap = false
        }
    }

    /// The Stories row, once the couple has shared a story.
    @ViewBuilder
    private var storiesRow: some View {
        if let stories, !stories.stories.isEmpty {
            MemoriesStoriesRow(stories: stories.stories) { isShowingStories = true }
        }
    }

    /// "Our places", once a memory or a Guess my spot round is on the map, so the map is
    /// found without the toolbar button. On a wide iPad it is the first card in the grid.
    @ViewBuilder
    private func mapCard(_ content: MemoriesMapContent) -> some View {
        if !content.placed.isEmpty {
            MemoriesMapCard(content: content, action: openMap)
        }
    }

    /// Newest first, in month sections. The headers scroll with the cards: a pinned header
    /// would need an opaque strip, which shows as a dark band over the tabs' light, and
    /// every card shows its own date anyway. A wide iPad shows one grid of cards instead.
    private func timeline(wide: Bool) -> some View {
        let map = viewModel.mapContent(rounds: gameRounds?.memoryMapEntries ?? [])
        let ids = memoryIDs
        let animation = reduceMotion ? nil : PaeoniaMotion.stateChange
        return ScrollViewReader { scroller in
            PaeoniaReadableScroll(
                maxWidth: wide ? PaeoniaSpacing.wideContentWidth : PaeoniaSpacing.readableContentWidth
            ) {
                VStack(spacing: PaeoniaSpacing.space16) {
                    storiesRow
                    timelineCards(map: map, wide: wide)
                }
                .padding(.top, PaeoniaSpacing.space16)
                // Stories and placed game rounds can arrive after the memories themselves.
                .animation(animation, value: stories?.stories.isEmpty == false)
                .animation(animation, value: map.placed.isEmpty)
                .animation(animation, value: ids)
                .padding(.bottom, PaeoniaSpacing.space32)
            }
            .onScrollNearEnd(showMore: $memoryLimit, of: ids.count)
            .keepsReadingRow(last: wide ? nil : ids.last, hasMore: memoryLimit.count < ids.count)
            .refreshable { await viewModel.refresh() }
            .onChange(of: savedMemoryID) { _, saved in
                guard let saved else { return }
                scroller.scrollTo(saved, anchor: .center)
                savedMemoryID = nil
            }
        }
    }

    /// One row and one ID per memory. A monthly heading belongs to the first
    /// card beneath it, so a lazy stack can find that card before laying it out.
    @ViewBuilder
    private func timelineCards(map: MemoriesMapContent, wide: Bool) -> some View {
        let months = shownMonths
        let records = months.flatMap(\.memories)
        if wide {
            PaeoniaAdaptiveGrid.memoryCards {
                mapCard(map)
                ForEach(records, id: \.snapshot.memoryID, content: memoryLink)
            }
        } else {
            let headings = Dictionary(uniqueKeysWithValues: months.compactMap { month in
                month.memories.first.map { ($0.snapshot.memoryID, month.monthStartUTC) }
            })
            LazyVStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                mapCard(map)
                ForEach(records, id: \.snapshot.memoryID) { record in
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                        if let date = headings[record.snapshot.memoryID] { monthHeader(date) }
                        memoryLink(record)
                    }
                }
            }
            .scrollTargetLayout()
        }
    }
}

private extension MemoriesScreen {
    func memoryLink(_ record: MemoryRecord) -> some View {
        let memoryID = record.snapshot.memoryID
        return NavigationLink(value: MemoriesDestination(memoryID: memoryID, zoomsFromCard: true)) {
            MemoryCardView(record: record, sendAgain: viewModel.notSentMemoryIDs.contains(memoryID) ? {
                Task { await viewModel.sendAgain(memoryID) }
            } : nil)
                .modifier(MemoryCardScrollDepth(isEnabled: !reduceMotion))
        }
        .buttonStyle(.paeoniaPressableCard)
        .zoomSource(
            record.snapshot.memoryID,
            in: reduceMotion ? nil : memoryZoom,
            cornerRadius: PaeoniaRadius.card
        )
        // Siri can tell which memory "this one" is from what is on screen.
        .appEntityIdentifier(EntityIdentifier(for: MemoryAlbumEntity.self, identifier: record.snapshot.memoryID))
    }

    func monthHeader(_ date: Date) -> some View {
        Text(date.formatted(MemoryDateStyle.month))
            .font(PaeoniaTypography.sectionTitle)
            .foregroundStyle(.paeoniaTextPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .paeoniaLabelInset()
            .padding(.top, PaeoniaSpacing.space8)
            .accessibilityAddTraits(.isHeader)
    }

    /// The Stories row is where the timeline has it, so it stays put when the first memory comes.
    /// The invitation sits in the middle of the space under it.
    func emptyState(wide: Bool) -> some View {
        PaeoniaReadableScroll(
            maxWidth: wide ? PaeoniaSpacing.wideContentWidth : PaeoniaSpacing.readableContentWidth,
            fillsHeight: true
        ) {
            VStack(spacing: 0) {
                storiesRow
                    .padding(.top, PaeoniaSpacing.space16)
                invitation
                    .paeoniaOpticallyCentered()
            }
            // Stories can arrive after the empty state itself.
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: stories?.stories.isEmpty == false)
        }
        .refreshable { await viewModel.refresh() }
    }

    var invitation: some View {
        PaeoniaEmptyStateView(
            title: .memoriesEmptyTitle,
            message: .memoriesEmptyMessage,
            illustration: .memoriesPhotoStack
        ) {
            addButtons
                .frame(maxWidth: 280)
                .padding(.top, PaeoniaSpacing.space8)
        }
        .padding(.vertical, PaeoniaSpacing.space24)
    }

    var addButtons: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            Button {
                openCreate()
            } label: {
                Text(viewModel.hasDraft ? .memoriesDraftResume : .memoriesEmptyAction)
            }
            if viewModel.canAttachPhotos, camera.isAvailable() {
                Button(action: openCamera) {
                    Image(systemName: "camera.fill")
                        .font(.title3)
                        // What the button's own margins leave of its circle. The icon is wider, and
                        // hangs out as far on both sides.
                        .frame(width: PaeoniaSpacing.buttonHeight - 2 * PaeoniaSpacing.space16)
                }
                .frame(width: PaeoniaSpacing.buttonHeight)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .accessibilityLabel(Text(.memoriesEditorTakePhoto))
                .accessibilityIdentifier("memories.camera")
            }
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
    }

    /// The day and within-day order comes from `MemoryTimeline.grouped`; each card
    /// carries its own date, so sections are per month rather than per day.
    var months: [MemoryTimelineMonth] {
        MemoryTimeline.months(viewModel.timeline)
    }

    /// The months that hold the first `memoryLimit.count` memories, the last one cut short.
    var shownMonths: [MemoryTimelineMonth] {
        var shown: [MemoryTimelineMonth] = []
        var remaining = memoryLimit.count
        for month in months where remaining > 0 {
            let memories = Array(month.memories.prefix(remaining))
            shown.append(MemoryTimelineMonth(id: month.id, monthStartUTC: month.monthStartUTC, memories: memories))
            remaining -= memories.count
        }
        return shown
    }

    var memoryIDs: [UUID] {
        viewModel.timeline.flatMap { $0.memories.map(\.snapshot.memoryID) }
    }

    /// Opens the camera for a memory of its own. A saved draft that can't be opened comes first,
    /// because the photo could not join it if the person closes the photo's form. So does an
    /// earlier photo whose only saved copy the next one would replace.
    func openCamera() {
        if viewModel.draftFailure == .read { viewModel.restoreDraft() }
        viewModel.restoreCameraDraft()
        guard !viewModel.isCameraFree else { return isCameraRequested = true }
        openCreate()
        offersCameraCopy = true
    }

    /// Opens the new-memory form. A fresh (empty) draft defaults its date to today;
    /// a draft left over from an earlier dismissal is restored untouched.
    func openCreate() {
        if viewModel.draftFailure == .read { viewModel.restoreDraft() }
        viewModel.restoreCameraDraft()
        var draft = viewModel.draft
        if draft.isEmpty { draft = MemoryDraft(id: draft.id) }
        draft.visitID = nil
        if draft != viewModel.draft { viewModel.updateDraft(draft) }
        // A draft that opens comes first, so "the saved draft" never seems to be that one.
        offersCameraCopy = viewModel.draft.isEmpty
        isCreating = true
    }

    /// Opens the memory while its form still covers the screen, so it is there when the form slides
    /// away. Behind it the timeline goes to the memory's card, which can be years down the list.
    func showSaved(_ memoryID: UUID) -> Bool {
        // Something else can have closed the form while it saved, and then the person is elsewhere.
        guard isCreating || isKeepingPhoto, !isShowingMap, !isShowingStories else { return false }
        if let index = memoryIDs.firstIndex(of: memoryID) {
            while memoryLimit.count <= index { memoryLimit.showMore(of: memoryIDs.count) }
        }
        savedMemoryID = memoryID
        return openSavedMemory(memoryID)
    }

    func showBanner(for notice: MemoriesNotice?) {
        guard let notice else { return }
        bannerCenter.show(notice.banner)
        viewModel.dismissNotice()
    }
}

/// A card dims and shrinks a little as it scrolls out past the top or bottom edge, and
/// comes back as it scrolls in.
private struct MemoryCardScrollDepth: ViewModifier {
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            // A card taller than the screen counts as in view once a third of it shows, so it
            // never stays dimmed while it fills the screen.
            content.scrollTransition(.interactive.threshold(.visible(0.3))) { card, phase in
                card
                    .scaleEffect(1 - 0.035 * abs(phase.value))
                    .opacity(1 - 0.28 * abs(phase.value))
            }
        } else {
            content
        }
    }
}
