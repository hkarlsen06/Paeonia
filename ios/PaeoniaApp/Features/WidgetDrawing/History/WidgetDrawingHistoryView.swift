import SwiftUI
import UIKit

/// Builds the gateway the history timeline reads through, falling back to a
/// no-op when no Convex client is configured (previews, signed-out states).
nonisolated enum WidgetDrawingHistoryFactory {
    static func makeGateway() -> any WidgetCanvasGateway {
        guard let client = try? PaeoniaConvexClientProvider.shared.client() else {
            return NoOpWidgetCanvasGateway()
        }
        return LiveWidgetCanvasGateway(client: client)
    }
}

/// A paginated, newest-first timeline of the couple's saved drawings. Each entry
/// shows who drew it above and when it was saved below. Authors can correct descriptions.
struct WidgetDrawingHistoryView: View {
    @State private var viewModel: WidgetDrawingHistoryViewModel
    private let thumbnailLoader: any WidgetRevisionThumbnailLoading
    private let initialRevisionID: UUID?
    @State private var shareable: PaeoniaShareable?
    @State private var visibleRevisionID: UUID?
    @State private var readingRevisionID: UUID?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.threadChatContext) private var context
    @Environment(\.mediaAlternativeEditingService) private var editingService
    @Environment(\.dismiss) private var dismiss
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    init(
        viewModel: WidgetDrawingHistoryViewModel, thumbnailLoader: any WidgetRevisionThumbnailLoading,
        initialRevisionID: UUID? = nil
    ) {
        _viewModel = State(initialValue: viewModel)
        self.thumbnailLoader = thumbnailLoader
        self.initialRevisionID = initialRevisionID
    }

    /// Production composition: a live gateway shared by the timeline reads and
    /// the thumbnail loader, with the last-known nicknames for labeling.
    init(initialRevisionID: UUID? = nil) {
        let gateway = WidgetDrawingHistoryFactory.makeGateway()
        let loader = WidgetRevisionThumbnailLoader(gateway: gateway)
        self.init(
            viewModel: WidgetDrawingHistoryViewModel(
                gateway: gateway,
                identity: WidgetSyncIdentityStore.shared.load(),
                exporter: loader
            ),
            thumbnailLoader: loader, initialRevisionID: initialRevisionID
        )
    }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.paeoniaBackgroundSecondary)
                .closesOnSwipeRight { dismiss() }
                .navigationTitle(Text(.widgetHistoryTitle))
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.paeoniaBackgroundSecondary, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        PaeoniaToolbarClose { dismiss() }
                    }
                }
        }
        .preferredColorScheme(.dark)
        // A sheet draws its own banners, such as the one that says a star could not be saved.
        .paeoniaBanner(bannerCenter)
        .task {
            await viewModel.loadInitialIfNeeded(focusingOn: initialRevisionID)
            for await change in LocalStoreChanges.changes(in: .pendingOperations) {
                guard !Task.isCancelled else { return }
                guard change.ownerUserID == nil || change.ownerUserID == context.participants.currentUserID else {
                    continue
                }
                await viewModel.refreshDescriptions(service: editingService, context: context)
            }
        }
        .task(id: viewModel.items.map(\.id)) {
            await viewModel.refreshDescriptions(service: editingService, context: context)
        }
        // The live canvas feed saved a new drawing while the timeline is open.
        .onReceive(NotificationCenter.default.publisher(for: .paeoniaWidgetCanvasDidUpdate)) { _ in
            Task {
                await viewModel.refreshNewest()
                await viewModel.refreshDescriptions(service: editingService, context: context)
            }
        }
        .paeoniaShareSheet(item: $shareable)
    }

    private var content: some View {
        ZStack {
            switch viewModel.phase {
            case .loading:
                PaeoniaLoadingState { DrawingHistoryPlaceholder() }
            case let .failed(failure):
                PaeoniaScreenScroll { failedState(failure) }
            case .loaded:
                if viewModel.isEmpty {
                    PaeoniaScreenScroll { emptyState }
                } else {
                    timeline
                }
            }
        }
        // The placeholder and the timeline crossfade without moving the rows.
        .animation(PaeoniaMotion.stateChange, value: viewModel.phase)
    }

    private var timeline: some View {
        ScrollViewReader { proxy in
            PaeoniaReadableScroll {
                timelineRows
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollPosition(id: $visibleRevisionID, anchor: .top)
            .onScrollPhaseChange { _, phase, context in
                // Remember where the reader stopped. Shorter rows can briefly
                // put the end of the list here while text is resizing.
                guard phase == .idle else { return }
                let anchor = context.geometry.readingAnchor
                readingRevisionID = anchor == nil || anchor == .bottom ? nil : visibleRevisionID
            }
            .onChange(of: dynamicTypeSize) {
                if let readingRevisionID { proxy.scrollTo(readingRevisionID, anchor: .top) }
            }
            .onScrollNearEnd(hasMore: viewModel.hasMore) {
                Task { await viewModel.loadMoreIfNeeded() }
            }
            .task {
                await Task.yield()
                if let initialRevisionID, !Task.isCancelled {
                    // The first idle event belongs to the top of the new list.
                    // The position binding starts reporting rows on the first drag.
                    readingRevisionID = initialRevisionID
                    proxy.scrollTo(initialRevisionID, anchor: .top)
                }
            }
        }
    }

    private var timelineRows: some View {
        LazyVStack(spacing: PaeoniaSpacing.space24) {
            ForEach(viewModel.items) { item in
                WidgetDrawingHistoryRow(
                    item: item,
                    loader: thumbnailLoader,
                    onShare: { share(item) }
                )
                .id(item.id)
            }

            if viewModel.isLoadingMore {
                ProgressView()
                    .tint(.paeoniaAccentPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, PaeoniaSpacing.space8)
            }

            if viewModel.loadMoreFailed {
                loadMoreFailedRow
            }
        }
        .scrollTargetLayout()
        .padding(.vertical, PaeoniaSpacing.space20)
    }

    private func share(_ item: WidgetDrawingHistoryItem) {
        Task {
            do {
                shareable = try await viewModel.prepareShare(for: item, service: editingService, context: context)
            } catch {
                bannerCenter.show(.error(message: String(localized: .mediaAccessibilityLoadFailed)))
            }
        }
    }

    /// Shown below the last row when an older page failed to load. The last row's
    /// own load only fires once, so this button is the way to try again.
    private var loadMoreFailedRow: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Text(.widgetHistoryLoadMoreFailed)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)

            Button {
                Task { await viewModel.retryLoadMore() }
            } label: {
                Text(.widgetHistoryRetry)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyState: some View {
        PaeoniaEmptyStateView(
            title: .widgetHistoryEmptyTitle,
            systemImage: "photo.on.rectangle.angled"
        )
        .contentMargins(for: .container, edges: .horizontal)
    }

    private func failedState(_ failure: PaeoniaFailure) -> some View {
        PaeoniaEmptyStateView(
            title: .widgetHistoryErrorTitle,
            // Only a phone without a connection is told to check it.
            message: failure == .offline ? .commonOfflineMessage : .commonLoadFailedMessage,
            systemImage: "exclamationmark.triangle"
        ) {
            VStack(spacing: PaeoniaSpacing.space8) {
                Button {
                    Task { await viewModel.retry() }
                } label: {
                    Text(.widgetHistoryRetry)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                if failure == .other {
                    PaeoniaSupportLink()
                }
            }
        }
        .contentMargins(for: .container, edges: .horizontal)
    }
}

/// One drawing in the timeline, laid out like a chat bubble: the signed-in
/// person's drawings sit on the trailing edge, the partner's on the leading
/// edge, with the nickname above and the save time below on the matching side.
private struct WidgetDrawingHistoryRow: View {
    let item: WidgetDrawingHistoryItem
    let loader: any WidgetRevisionThumbnailLoading
    let onShare: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: item.isMine ? .trailing : .leading, spacing: PaeoniaSpacing.space8) {
            Text(item.authorName ?? String(localized: .widgetHistoryUnknownAuthor))
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)

            WidgetDrawingHistoryThumbnail(
                item: item,
                loader: loader,
                onShare: onShare
            )
            .drawingPreviewWidth()

            MediaAlternativeReadout(text: item.accessibilityText, isVoice: false,
                                    sourceVersion: item.descriptionVersion, isDrawing: true,
                                    editingTarget: item.isMine ? .widgetDrawing(revisionID: item.id) : nil)

            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: item.isMine ? .trailing : .leading, spacing: PaeoniaSpacing.space4))
                : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
            layout {
                Text(item.createdAt, format: Date.FormatStyle(date: .abbreviated, time: .shortened))
                    .font(PaeoniaTypography.caption)
                    .monospacedDigit()
                    .foregroundStyle(.paeoniaTextSecondary)
                // The partner's drawings take the user's reaction. Their own show what the partner chose.
                ReactionControl(target: .widgetDrawing(item.id), canReact: !item.isMine)
            }
        }
        .multilineTextAlignment(item.isMine ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: item.isMine ? .trailing : .leading)
    }
}

/// Lazily loads and renders a revision's thumbnail over the same plum container
/// the widget uses, so the timeline reads like a stack of Home Screen widgets.
private struct WidgetDrawingHistoryThumbnail: View {
    let item: WidgetDrawingHistoryItem
    let loader: any WidgetRevisionThumbnailLoading
    let onShare: () -> Void
    @State private var loadState: LoadState = .loading
    /// Bumped by the retry button to restart the load task for the same drawing.
    @State private var attempt = 0

    private enum LoadState: Equatable {
        case loading
        case loaded(UIImage)
        case failed
    }

    private struct LoadKey: Equatable {
        let revisionID: UUID
        let attempt: Int
    }

    var body: some View {
        // The plum square defines the size on its own, so the box is identical
        // whether the spinner, the retry glyph, or the loaded drawing is on top.
        // The box never changes size when the load finishes or fails.
        Rectangle()
            .fill(.paeoniaBackgroundPrimary)
            .aspectRatio(1, contentMode: .fit)
            .overlay { stateContent }
            .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: PaeoniaRadius.radius20, style: .continuous)
                    .strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault)
            }
            // Offer the share button only once the drawing is on screen, so the
            // person can see what they're sharing and we don't export a blank box.
            // Sits in the top-trailing corner so it stays clear of centered ink.
            .overlay(alignment: .topTrailing) {
                if case .loaded = loadState {
                    WidgetDrawingShareButton(action: onShare)
                        .padding(PaeoniaSpacing.space4)
                }
            }
            // The star sits in the top-leading corner, for the same reason.
            .overlay(alignment: .topLeading) {
                if case .loaded = loadState {
                    FavoriteStarOverlayButton(target: .widgetDrawing(item.id), identifier: "widget.history.star")
                        .padding(PaeoniaSpacing.space4)
                }
            }
            // The finished drawing (and its share button) fades in over the spinner
            // instead of snapping into the box the moment the download lands.
            .animation(PaeoniaMotion.stateChange, value: loadState)
            .task(id: LoadKey(revisionID: item.id, attempt: attempt)) {
                await load()
            }
    }

    @ViewBuilder
    private var stateContent: some View {
        switch loadState {
        case .loading:
            ProgressView()
                .tint(.paeoniaAccentPrimary)
        case .loaded(let uiImage):
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFit()
                .accessibilityLabel(Text(item.accessibilityText ?? String(localized: .drawingGeometryMissing)))
        case .failed:
            DrawingPreviewRetry {
                loadState = .loading
                attempt += 1
            }
        }
    }

    private func load() async {
        let data = await loader.thumbnailPNG(for: item.drawingReference, canvasSide: item.canvasSide)
        // A cancelled load (the row left the screen, or a retry replaced it) says
        // nothing about whether the drawing can load.
        guard !Task.isCancelled else {
            return
        }
        if let data, let uiImage = UIImage(data: data) {
            loadState = .loaded(uiImage)
        } else {
            loadState = .failed
        }
    }
}

/// A small round button on a thumbnail's top edge that opens the share sheet,
/// where the drawing can be sent on or saved to Photos.
private struct WidgetDrawingShareButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "square.and.arrow.up")
                .font(.footnote.weight(.bold))
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle())
        .accessibilityLabel(Text(.commonShare))
    }
}

private extension View {
    /// Keep room on the opposite side for the alternating conversation, even on a wide canvas.
    func drawingPreviewWidth() -> some View {
        containerRelativeFrame(.horizontal) { width, _ in min(width, PaeoniaSpacing.readableContentWidth) * 0.6 }
    }
}

private struct DrawingHistoryPlaceholder: View {
    var body: some View {
        VStack(spacing: PaeoniaSpacing.space24) {
            ForEach([true, false], id: \.self) { isMine in
                VStack(alignment: isMine ? .trailing : .leading, spacing: PaeoniaSpacing.space8) {
                    PaeoniaSkeletonLine(width: 72)
                    RoundedRectangle(cornerRadius: PaeoniaRadius.radius20, style: .continuous)
                        .fill(.paeoniaBackgroundPrimary)
                        .aspectRatio(1, contentMode: .fit)
                        .drawingPreviewWidth()
                    PaeoniaSkeletonLine(width: 132)
                }
                .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
            }
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.vertical, PaeoniaSpacing.space20)
        .paeoniaReadableWidth()
        .frame(maxHeight: .infinity, alignment: .top)
        .clipped()
    }
}

/// The whole canvas retries. The label can fall back to the glyph in a small preview at large text sizes.
struct DrawingPreviewRetry: View {
    let retry: () -> Void

    var body: some View {
        Button(action: retry) {
            ViewThatFits {
                VStack(spacing: PaeoniaSpacing.space8) {
                    glyph
                    Text(.widgetHistoryRetry)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .multilineTextAlignment(.center)
                }
                .padding(PaeoniaSpacing.space12)
                glyph
            }
            .foregroundStyle(.paeoniaAccentPrimary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityLabel(Text(.widgetHistoryThumbnailFailed))
    }

    private var glyph: some View {
        Image(systemName: "arrow.clockwise")
            .font(.title3.weight(.semibold))
            .accessibilityHidden(true)
    }
}
