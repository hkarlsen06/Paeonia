import SwiftUI

/// Opens one finished story from "Our stories". It reads the story from the
/// cache or the server, then shows it as the finished page.
struct StoryChainHistoryDetailHost: View {
    let history: StoryChainHistoryViewModel
    let storyID: UUID

    private enum Load {
        case loading
        case loaded(RemoteStoryChainStory)
        case failed(PaeoniaFailure)
    }

    @State private var load = Load.loading

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.paeoniaBackgroundSecondary, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .preferredColorScheme(.dark)
            // There as the screen opens. A button that came with the story would push the others aside.
            .paeoniaShareToolbar(shareable, keepsPlace: !hasFailed, identifier: "storyChain.history.share")
            .gameConversationToolbar(hasFailed ? nil : .storyChain(storyID), result: story.map { .storyChain($0) })
            .favoriteToolbarItem(
                .storyChainStory(storyID),
                isShown: !hasFailed,
                identifier: "storyChain.history.star"
            )
            .task { await loadStory() }
            .accessibilityIdentifier("storyChain.history.detail")
    }

    private var story: RemoteStoryChainStory? {
        if case let .loaded(story) = load { return story }
        return nil
    }

    private var hasFailed: Bool {
        if case .failed = load { return true }
        return false
    }

    private var shareable: PaeoniaShareable? {
        guard let story, let title = story.title else { return nil }
        return StoryChainShare.shareable(
            title: title, number: story.storyNumber, content: history.pageContent(of: story))
    }

    @ViewBuilder
    private var content: some View {
        switch load {
        case .loading:
            GameLoadingIndicator()
                .controlSize(.large)
        case let .loaded(story):
            StoryChainHistoryDetailScreen(story: story, history: history)
        case let .failed(failure):
            PaeoniaLoadFailureView(
                failure: failure,
                offlineTitle: .storyChainOfflineTitle,
                offlineMessage: .storyChainHistoryOfflineMessage,
                failedMessage: .storyChainHistoryStoryFailedMessage
            ) {
                Button {
                    Task { await loadStory() }
                } label: {
                    Text(.commonTryAgain)
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
                .accessibilityIdentifier("storyChain.history.retry")
            }
            .contentMargins(for: .container, edges: .horizontal)
            .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
        }
    }

    private func loadStory() async {
        if case .failed = load {
            show(.loading)
        }
        do {
            if let story = try await history.loadStory(id: storyID) {
                show(.loaded(story))
            } else if !Task.isCancelled {
                // The couple has no such story, which no connection would fix.
                show(.failed(.other))
            }
        } catch {
            if !Task.isCancelled {
                show(.failed(PaeoniaFailure(error)))
            }
        }
    }

    /// Crossfades from the spinner or the failure to what comes next.
    private func show(_ next: Load) {
        withAnimation(PaeoniaMotion.stateChange) { load = next }
    }
}

/// A finished story without the reveal: the title, the byline, the whole text,
/// the flower, how long it is, and a note that stars are private. The star is in
/// the toolbar.
struct StoryChainHistoryDetailScreen: View {
    let story: RemoteStoryChainStory
    let history: StoryChainHistoryViewModel

    var body: some View {
        StoryChainPageScroll {
            StoryChainPageView(
                content: history.pageContent(of: story),
                eyebrow: Text(.storyChainStoryNumber(story.storyNumber)),
                title: story.title,
                byline: byline,
                youLabel: String(localized: .storyChainPageYou),
                openingLabel: String(localized: .storyChainPageOpening),
                lineInfo: { line in lineInfo(for: line) },
                trailing: { ending }
            )
            .padding(.top, PaeoniaSpacing.space16)
            .padding(.bottom, PaeoniaSpacing.space32)
        }
        .scrollBounceBehavior(.basedOnSize)
        .gameScrollFade()
    }

    private var byline: Text? {
        story.finishedAt.map { finishedAt in
            let date = finishedAt.formatted(.dateTime.month(.abbreviated).day())
            return Text(.storyChainFinishedByline(history.partnerName, date))
        }
    }

    private func lineInfo(for line: StoryChainPageLine) -> some View {
        StoryChainLineInfoPopover(
            name: line.authorName,
            isMine: line.isMine,
            mediaAssetID: nil,
            createdAt: line.createdAt,
            usedDare: line.usedDare
        )
    }

    private var ending: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            StoryChainOrnament(isShown: true)
            StoryChainStatsLine(lineCount: story.lines.count, dareCount: story.usedDareCount)
            ReactionSection(target: .storyChainStory(story.id), alignment: .center)
        }
        .frame(maxWidth: .infinity)
    }
}

private extension StoryChainHistoryViewModel {
    func pageContent(of story: RemoteStoryChainStory) -> StoryChainPageContent {
        story.pageContent(
            currentUserID: currentUserID,
            youName: String(localized: .storyChainPageYou),
            partnerName: partnerName
        )
    }
}
