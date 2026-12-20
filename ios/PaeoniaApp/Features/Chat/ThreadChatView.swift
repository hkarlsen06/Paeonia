import AppIntents
import SwiftUI

/// The page of one chat, laid out like a group chat. A couple has one chat per question,
/// one per memory and one per story. A memory's or a story's chat opens with its header
/// card and then the messages in the order they happened.
///
/// A question's page stacks every day the question came up, oldest first. Each day
/// is Paeonia's question, then both answers as bubbles from the people who wrote them,
/// and the conversation follows in the order it happened. Until some day has both
/// answers revealed the page shows what is there and says who it is waiting for, with
/// no composer.
///
/// The chat has row gestures (swipe to reply, swipe left for times, swipe right to go
/// back), a long-press menu with reactions, and a composer of its own. The rows come
/// from a cached `ThreadChatProjection`, and the list redraws only rows whose content
/// changed, so scrolling stays smooth.
struct ThreadChatView: View {
    private static let bottomComposerClearance: CGFloat = 14
    /// Long enough for the reveal's entrance wait, build-up, bounce, sparkles, and petals to finish.
    private static let revealDuration: Duration = .seconds(2.4)
    /// How far up the list scrolls before the button back to the newest message shows.
    private static let scrollToNewestThreshold: CGFloat = 240
    /// How far from the oldest loaded message the list asks for older ones, about two screens.
    private static let olderMessagesLoadDistance: CGFloat = 1_600

    @State var viewModel: ThreadChatViewModel
    /// The day a question's chat opened from. Nil for a memory's or a story's chat.
    let question: DailyChallengeQuestion?
    let participants: DailyChallengeParticipants
    var onReport: ((PrivacyReportTarget) -> Void)?
    /// The user's answer while it is still sending, shown on the waiting page until
    /// this phone has it.
    var sendingAnswer: DailySendingPreview?
    /// Swiping right calls this instead of `dismiss`, for a page that owns its cover.
    var onClose: (() -> Void)?
    /// Opens the memory or story the header card shows. Nil leaves the card without a tap.
    var onOpenHeader: (() -> Void)?
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.partnerOverlayTracksSlide) private var tracksSlide
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.threadChatContext) private var chatContext
    @Environment(\.dailyRevealMorph) private var revealMorph
    @Environment(\.avatarStyling) var avatarStyling
    @State private var isVisible = false
    @State var composerHeight: CGFloat = 0
    @State private var mediaViewer: PaeoniaImageViewerSelection?
    /// The partner's view-once message open in its viewer.
    @State private var viewOnceMessage: ThreadChatMessage?
    @Namespace private var viewOnceZoom
    @State private var viewOncePhotos = ThreadChatViewOncePhotos()
    @State private var cameraMode: ThreadChatCameraMode?
    @State private var projectionStore = ThreadChatProjectionStore()
    @State private var timestampReveal = ThreadChatTimestampReveal()
    @State private var highlightedRowID: String?
    /// The list's latest scroll. A new request scrolls once, even to the same target.
    @State private var scrollRequest: ThreadChatScrollRequest?
    @State var menu = ThreadChatMenuPresenter()
    @State private var isAwayFromNewest = false
    @State private var didApplyOpeningScroll = false
    /// The page opened before the server's list of days arrived, so it scrolls once more
    /// when the list does.
    @State private var openedWithoutRounds = false
    @State private var openingInteraction: Int?
    @State private var didRevealPartnerAnswer = false
    @State private var revealMoments = DailyChatRevealMoments()
    @State private var viewportFrame = CGRect.zero
    @State private var readViewport = ThreadChatReadViewport()
    @State private var openingReadTask: Task<Void, Never>?

    init(
        viewModel: ThreadChatViewModel,
        question: DailyChallengeQuestion? = nil,
        participants: DailyChallengeParticipants,
        onReport: ((PrivacyReportTarget) -> Void)? = nil,
        sendingAnswer: DailySendingPreview? = nil,
        onClose: (() -> Void)? = nil,
        onOpenHeader: (() -> Void)? = nil
    ) {
        _viewModel = State(initialValue: viewModel)
        self.question = question
        self.participants = participants
        self.onReport = onReport
        self.sendingAnswer = sendingAnswer
        self.onClose = onClose
        self.onOpenHeader = onOpenHeader
    }

    var body: some View {
        let tracksControls = isVisible && !tracksSlide
        return Group {
            if viewModel.isChatAvailable { chat } else { waitingPage }
        }
        .partnerOverlayRegion(.writing, isActive: tracksControls)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { viewportFrame = $0 }
        // Only while on screen, because a chat left open on another tab must not lift the banner,
        // the call bubble or the partner's avatar on this one.
        .preference(
            key: PaeoniaBannerBottomEdgeKey.self,
            // The composer can report before the viewport on the first frame.
            // Its height alone would put the bottom boundary above the screen.
            value: isVisible && viewModel.isChatAvailable && composerHeight > 0 && viewportFrame.height > composerHeight
                ? viewportFrame.maxY - composerHeight : nil
        )
        .onChange(of: messageViewport, initial: true) { readViewport.frame = messageViewport }
        .paeoniaReadableWidth()
        .paeoniaScreenBackground()
        .chatConversationOnScreenForSiri(viewModel.subject)
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .favoriteToolbarItem(questionFavorite, identifier: "dailyChat.star")
        .task(id: viewModel.isChatAvailable) {
            guard viewModel.isChatAvailable else { return }
            // Observe live updates and store changes concurrently with load so newest messages
            // and partner updates show right away without waiting behind older-page revalidation.
            async let loading: Void = viewModel.load()
            async let observing: Void = viewModel.observeLiveUpdates()
            _ = await (loading, observing)
        }
        .onChange(of: participants) { _, participants in
            viewModel.refreshParticipants(participants)
        }
        .onChange(of: question) { _, question in
            if let question { viewModel.refreshQuestion(question) }
        }
        .task(id: viewModel.isChatAvailable) {
            guard viewModel.isChatAvailable else { return }
            await viewModel.presence.observe()
        }
        .onChange(of: viewModel.expandedGameResultIDs, initial: true) {
            viewModel.syncExpandedGameResultObservers()
        }
        .onChange(of: viewModel.gameReferences.map(\.id)) {
            viewModel.syncExpandedGameResultObservers()
        }
        .onAppear {
            isVisible = true
            updateVisibility()
            if didApplyOpeningScroll { resumeReadVisibility() }
        }
        .onDisappear {
            isVisible = false
            readViewport.isReady = false
            openingReadTask?.cancel()
            viewModel.stopExpandedGameResultObservers()
            updateVisibility()
        }
        .onChange(of: scenePhase) { updateVisibility() }
        .onChange(of: isUncovered) { updateVisibility() }
        // A question's chat can open up while it is on screen, when the partner answers.
        .onChange(of: viewModel.isChatAvailable) { updateVisibility() }
        .onChange(of: viewModel.presence.partnerIsTyping) { _, isTyping in
            guard isTyping else { return }
            AccessibilityNotification.Announcement(
                String(localized: .dailyChatTyping(viewModel.participants.partnerName))
            ).post()
        }
        .onChange(of: viewModel.notice) { showBanner() }
        .dismissResolvedChatBanners(for: viewModel, in: bannerCenter)
        .onChange(of: viewModel.hasReadStore) { applyOpeningScroll() }
        .onChange(of: viewModel.focusedGameResultID, initial: true) { _, id in
            if let id {
                scrollRequest = ThreadChatScrollRequest(target: .row(ThreadChatProjection.gameResultRowID(id)))
            }
        }
        .onChange(of: viewModel.hasLoadedRounds) { applyOpeningScroll() }
        .onChange(of: revealStartsPlaying, initial: true) { finishRevealAfterItPlays() }
        .paeoniaImageViewer(selection: $mediaViewer)
        .modifier(ThreadChatViewOnceCovers(
            viewModel: viewModel, openedMessage: $viewOnceMessage, cameraMode: $cameraMode,
            zoomNamespace: viewOnceZoom, photos: viewOncePhotos, zooms: !reduceMotion, onSent: scrollToNewest
        ))
        .dailyChatDeleteConfirmation(viewModel: viewModel)
    }

    var projectionInput: ThreadChatProjection.Input {
        ThreadChatProjection.Input(
            rounds: viewModel.chatRounds(reveal: revealStage),
            messages: viewModel.messages,
            currentUserID: viewModel.participants.currentUserID,
            partnerName: viewModel.participants.partnerName,
            youName: String(localized: .dailyChallengeChoiceYou),
            partnerIsTyping: viewModel.presence.partnerIsTyping,
            partnerLastReadMessageID: viewModel.presence.partnerLastReadMessageID,
            reactions: viewModel.chatReactions,
            header: viewModel.header,
            pendingAnswer: pendingAnswer,
            gameResults: viewModel.gameResultCards,
            expandedGameRunIDs: viewModel.expandedGameRunIDs
        )
    }

    private var navigationTitle: Text {
        switch viewModel.subject.kind {
        case .question: Text(.dailyChatNavigationTitle)
        case .memory: Text(.memoriesCommentsTitle)
        case .story: Text(.storiesRepliesTitle)
        case .game: Text(verbatim: viewModel.header?.title ?? String(localized: .gamesConversationNavigationTitle))
        case .couple: Text(.chatsCoupleChatTitle)
        }
    }

    /// The tabs hear that the chat is on screen even under the call's screen, because that is what makes
    /// this person's place the chat. Its open room, typing and read receipts wait until the call is small.
    private func updateVisibility() {
        let active = isVisible && scenePhase == .active
        viewModel.setScreenActive(active && isUncovered)
        chatContext.chatVisibilityChanged?(viewModel.subject, active)
    }

    private var isUncovered: Bool {
        PresenceFront.shared.state.shows(.anyPlace)
    }

    var projection: ThreadChatProjection {
        projectionStore.projection(for: projectionInput)
    }

}

// MARK: - Chat

extension ThreadChatView {
    private var chat: some View {
        let projection = projection
        return ZStack(alignment: .bottom) {
            ThreadChatList(
                sections: projection.highlightedSections(highlightedRowID, revealing: revealingRowID),
                scrollRequest: scrollRequest,
                // Older messages load about two screens before the list reaches its top, so a fast
                // scroll keeps going while they arrive. A request during a load would return at
                // once and leave the list waiting for a new drag before it asks again.
                olderMessages: ThreadChatOlderMessages(
                    hasMore: viewModel.hasOlderMessages && !viewModel.isLoadingOlderMessages,
                    triggerDistance: Self.olderMessagesLoadDistance,
                    load: { await viewModel.loadOlderMessages() }
                ),
                bottomInset: composerHeight + Self.bottomComposerClearance,
                canOpenMenu: { menuContent(for: projection.rowsByID[$0]) != nil },
                onOpenMenu: openMenu,
                // The list is upside down, so the offset is the distance from the newest message.
                onOffsetChange: { offset in
                    let isAway = offset > Self.scrollToNewestThreshold
                    if isAway != isAwayFromNewest { isAwayFromNewest = isAway }
                },
                onTimestampRevealChanged: handleBackgroundTimestampRevealChanged,
                onTimestampRevealEnded: handleBackgroundTimestampRevealEnded,
                row: { id in
                    if let row = projection.rowsByID[id] { messageRow(row) }
                }
            )
            composer
        }
        // The emoji keyboard of the long-press menu leaves the chat where it is.
        .ignoresSafeArea(menu.isPresented ? .keyboard : [])
        .overlay { chatEmptyState }
        .safeAreaInset(edge: .top, spacing: 0) { historyRetry }
        .overlay {
            ThreadChatNavigationGestureBridge { close() }
                .allowsHitTesting(false)
        }
        // In the middle, because the partner's avatar and the call bubble rest at the edges.
        .overlay(alignment: .bottom) { scrollToNewestButton }
        .onAppear {
            if openingInteraction == nil { openingInteraction = AppInteraction.generation }
            applyOpeningScroll()
        }
        .onDisappear { menu.dismiss(animated: false) }
        // A row that leaves the chat, such as a message its sender took back, takes its menu with it.
        .onChange(of: menu.rowID.map { projection.rowsByID[$0] == nil } ?? false) { _, isGone in
            if isGone { menu.dismiss(animated: true) }
        }
    }

    private var composer: some View {
        ThreadChatComposerHost(
            viewModel: viewModel, replyPreview: replyPreview,
            onSendText: { await showingNewest(after: viewModel.send($0)) },
            onSendAttachments: { await showingNewest(after: viewModel.send($0, attachments: $1)) },
            onSendVoice: {
                await showingNewest(after: viewModel.sendVoice(fileURL: $0, durationMs: $1, transcript: $2))
            },
            onOpenCamera: viewModel.canSendViewOnce
                // The composer slides in from the right by itself (`StoryComposerView`).
                ? { mode in withoutCoverSlide { cameraMode = mode } } : nil
        )
        .partnerOverlayRegion(.controls, isActive: isVisible && !tracksSlide)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
    }

    private var messageViewport: CGRect {
        CGRect(
            x: viewportFrame.minX, y: viewportFrame.minY, width: viewportFrame.width,
            height: max(0, viewportFrame.height - (viewModel.isChatAvailable ? composerHeight : 0))
        )
    }

    private func messageRow(_ row: ThreadChatRow) -> some View {
        let reactable = reactableItem(row)
        let tracksReadVisibility = (row.message != nil && row.message?.id == viewModel.newestDeliveredMessage?.id)
            || (row.answer != nil && !row.isCurrentUser)
        return ThreadChatMessageRow(
            row: row, participants: viewModel.participants,
            isDeleting: { viewModel.pendingDeletions.deletedAt(of: $0) != nil },
            isHighlighted: row.id == highlightedRowID,
            isRevealing: row.id == revealingRowID,
            revealMoments: revealMoments,
            onReply: replyAction(for: row).map { rowTap($0) },
            onReact: reactable.map { item in { (emoji: String) in react(emoji, to: item) } },
            ownReaction: reactable.flatMap { viewModel.ownReaction(to: $0) },
            reactionChoices: ReactionPalette.shared.emojis,
            onRetry: rowTap { retry(row.message) },
            onTapQuoted: rowTap(jumpToMessage),
            onOpenAttachment: rowTap(openAttachment),
            onOpenViewOnce: rowTap { viewOnceMessage = $0 },
            viewOnceZoomNamespace: reduceMotion ? nil : viewOnceZoom, viewOncePhotos: viewOncePhotos,
            onOpenHeader: onOpenHeader.map { rowTap($0) },
            onToggleGameResult: rowTap { reference in viewModel.toggleGameResult(reference) },
            onToggleGameRun: rowTap { viewModel.toggleGameRun($0) },
            onReplyGameResult: rowTap { viewModel.setReplyTarget($0) },
            onReloadGameResult: rowTap { reference in Task { await viewModel.loadGameResult(reference.source) } },
            timestampReveal: timestampReveal
        )
        .environment(\.threadChatMenu, menu)
        // The list's rows don't see the page's environment, so they get the avatar styling here,
        // the rows the answer screen morphs into get the morph, and the revealing answer waits for it.
        .environment(\.avatarStyling, avatarStyling)
        .environment(\.dailyRevealMorph, morphRowIDs.contains(row.id) ? revealMorph : nil)
        .environment(\.dailyRevealHold, row.id == revealingRowID ? revealMorph?.morph : nil)
        .modifier(ThreadChatReadVisibility(isEnabled: tracksReadVisibility, viewport: readViewport) { visible in
            updateReadVisibility(of: row, visible: visible)
        })
        .appEntityIdentifier(row.message.flatMap { message in
            message.isDeleted ? nil : EntityIdentifier(for: ChatMessageEntity.self, identifier: message.id)
        })
        .id(row.id)
    }

    private func updateReadVisibility(of row: ThreadChatRow, visible: Bool) {
        if let message = row.message, message.id == viewModel.newestDeliveredMessage?.id {
            viewModel.setNewestMessageVisible(visible)
        }
        if let answer = row.answer, !row.isCurrentUser {
            viewModel.setPartnerAnswerVisible(answer.answerID, isVisible: visible)
        }
    }

    // MARK: - Waiting

    /// The page before any day has both answers revealed: the question, your answer, and
    /// who the chat is waiting for. It uses the same rows as the chat.
    private var waitingPage: some View {
        let projection = projection
        return ScrollView {
            VStack(spacing: 0) {
                ForEach(projection.rowIDs, id: \.self) { id in
                    if let row = projection.rowsByID[id] {
                        messageRow(row)
                    }
                }
            }
            .padding(.vertical, PaeoniaSpacing.space12)
        }
        // Rows sit at the bottom, where the chat stacks them, so they stay put when the
        // partner's answer arrives and the page turns into the chat.
        .defaultScrollAnchor(.bottom)
        // The chat's own back swipe sits on its message list, which this page has none of.
        // A chat that closes itself, as an answer flow's does, closes on a swipe right here
        // too. A pushed chat keeps the system's back swipe.
        .closesOnSwipeRight(isEnabled: onClose != nil, perform: close)
    }

    private func showBanner() {
        guard let notice = viewModel.takeNotice() else { return }
        notice.show(in: bannerCenter, for: viewModel.subject)
    }
}

extension ThreadChatView {
    // MARK: - Actions

    private func retry(_ message: ThreadChatMessage?) {
        guard let message, message.delivery == .failed else { return }
        Task {
            if message.isViewOnce {
                await viewModel.resendViewOnce(message)
            } else if message.voice != nil {
                await viewModel.resendVoice(message)
            } else if !(message.attachments ?? []).isEmpty {
                await viewModel.resendAttachments(message)
            } else {
                _ = await viewModel.send(
                    message.body,
                    replacingFailed: message.clientOperationID,
                    replyTo: message.replyTo
                )
            }
        }
    }

    /// Opens the full-screen viewer with every photo, GIF and video in the chat, at the tapped
    /// one, so a swipe goes through the rest. Like Tidex's chat gallery. A message sent to view
    /// once opens only in its own viewer.
    private func openAttachment(_ tapped: ThreadChatAttachment) {
        guard let initial = ThreadChatAttachmentLayout.cacheKey(for: tapped) else { return }
        var items = viewModel.messages.filter { !$0.isViewOnce }.flatMap { message in
            (message.attachments ?? []).compactMap { viewerItem($0, of: message) }
        }
        if !items.contains(where: { $0.id == initial }) {
            items = [viewerItem(tapped, of: nil)].compactMap(\.self)
        }
        guard !items.isEmpty else { return }
        mediaViewer = PaeoniaImageViewerSelection(items: items, initialItemID: initial)
    }

    private func viewerItem(
        _ attachment: ThreadChatAttachment, of message: ThreadChatMessage?
    ) -> PaeoniaImageViewerItem? {
        guard let key = ThreadChatAttachmentLayout.cacheKey(for: attachment) else { return nil }
        switch attachment.kind {
        case .video:
            return PaeoniaImageViewerItem(id: key, accessibilityText: attachment.accessibilityText) { [viewModel] in
                // A send recorded while the viewer is open deletes the file it was tapped with,
                // and gives the video the uploaded id it plays from after that.
                var current = attachment
                if let message { current = await viewModel.currentAttachment(attachment, of: message) }
                return PaeoniaVideoFile(
                    url: try await ThreadChatAttachmentLayout.videoFile(of: current, priority: .playback),
                    mediaAssetID: current.mediaAssetID
                )
            }
        case .gif:
            return PaeoniaImageViewerItem(id: key, accessibilityText: attachment.accessibilityText) {
                await ThreadChatAttachmentLayout.imageData(of: attachment)
            }
        case .photo:
            return PaeoniaImageViewerItem(
                id: key,
                image: nil,
                accessibilityText: attachment.accessibilityText,
                imageLoader: { await Self.fullImage(of: attachment) }
            )
        }
    }

    /// The whole photo for the viewer, from this phone's copy or the downloaded file.
    @concurrent
    private nonisolated static func fullImage(of attachment: ThreadChatAttachment) async -> UIImage? {
        guard let data = await ThreadChatAttachmentLayout.imageData(of: attachment) else { return nil }
        return await MemoryImageDecoding.downsample(data, maxPixelSize: MemoryImageDecoding.fullScreenMaxPixelSize)
    }

    /// Tapping a quote scrolls to the message or answer it replies to and lights it up for a moment.
    private func jumpToMessage(_ target: ThreadChatItemID) {
        let rowID: String
        switch target {
        case let .message(messageID):
            guard let message = viewModel.message(withID: messageID), !message.isDeleted else { return }
            rowID = ThreadChatProjection.rowID(for: message)
        case let .answer(answerID):
            rowID = ThreadChatProjection.answerRowID(for: answerID)
            guard projection.rowsByID[rowID] != nil else { return }
        case let .gameResult(source):
            Task { await viewModel.focusGameResult(source: source, result: nil) }
            return
        }
        scrollRequest = ThreadChatScrollRequest(target: .row(rowID))
        Task { @MainActor in
            highlightedRowID = rowID
            try? await Task.sleep(for: ThreadChatHighlightFlash.duration)
            if highlightedRowID == rowID { highlightedRowID = nil }
        }
    }

    private var scrollToNewestButton: some View {
        ZStack {
            if isAwayFromNewest {
                Button(action: scrollToNewest) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 16, weight: .bold))
                }
                .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
                .accessibilityLabel(Text(.dailyChatComposerScrollToNewest))
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.buttonPress, value: isAwayFromNewest)
        .padding(.bottom, composerHeight + PaeoniaSpacing.space8)
    }

    /// The person's own send lands at the bottom, so the list goes there to show it.
    private func showingNewest(after sent: Bool) -> Bool {
        if sent { scrollToNewest() }
        return sent
    }

    private func scrollToNewest() {
        scrollRequest = ThreadChatScrollRequest(target: .newest)
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    /// The day the page was opened from, when the chat shows its partner's answer.
    private var revealedRound: DailyChallengeQuestion? {
        guard viewModel.isChatAvailable,
              let round = viewModel.rounds.first(where: { $0.id == viewModel.question?.id }),
              round.partnerAnswerDetail?.canViewAnswer == true
        else { return nil }
        return round
    }

    /// A partner's answer the user hasn't seen is the payoff, so its bubble plays the
    /// reveal, haptics included (`dailyChatAnswerReveal`), and the day's pick card waits for
    /// it. It is worked out in the body, not set after the page shows, so the bubble is
    /// hidden from its first frame.
    private var revealStage: DailyChatRevealStage? {
        guard viewModel.revealsPartnerAnswer, let round = revealedRound else { return nil }
        return didRevealPartnerAnswer ? .landed(round.id) : .playing(round.id)
    }

    private var revealingRowID: String? {
        guard case .playing = revealStage else { return nil }
        return revealedRound?.partnerAnswerDetail.map { ThreadChatProjection.answerRowID(for: $0.answerID) }
    }

    /// The day's question and the user's answer, which the answer screen's copies morph into.
    private var morphRowIDs: Set<String> {
        guard revealMorph != nil, let round = revealedRound else { return [] }
        var ids: Set<String> = [ThreadChatProjection.questionRowID(for: round.id)]
        if let ownAnswerID = round.ownAnswerDetail?.answerID {
            ids.insert(ThreadChatProjection.answerRowID(for: ownAnswerID))
        }
        return ids
    }

    /// The reveal plays once the answer screen's morph into the chat has landed.
    private var revealStartsPlaying: Bool {
        revealingRowID != nil && revealMorph?.morph.hasLanded != false
    }

    private func finishRevealAfterItPlays() {
        guard revealStartsPlaying else { return }
        Task { @MainActor in
            try? await Task.sleep(for: Self.revealDuration)
            didRevealPartnerAnswer = true
        }
    }

    private func resumeReadVisibility() {
        readViewport.isReady = false
        openingReadTask?.cancel()
        openingReadTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            readViewport.isReady = true
        }
    }

    /// The page opens on the day it was opened from, or on the newest message when people
    /// have written since that day began. The chat is usually read before the screen
    /// opens, so this runs as the list first fills, not after it was shown. A page that
    /// opened before the server's list of days arrived scrolls again when the list does.
    private func applyOpeningScroll() {
        guard viewModel.hasReadStore, let openingInteraction else { return }
        if !didApplyOpeningScroll {
            didApplyOpeningScroll = true
            openedWithoutRounds = !viewModel.hasLoadedRounds
        } else if openedWithoutRounds, viewModel.hasLoadedRounds {
            openedWithoutRounds = false
        } else {
            return
        }
        resumeReadVisibility()
        guard openingInteraction == AppInteraction.generation else { return }
        switch viewModel.openingScroll {
        case .newestMessage:
            break
        case .oldestRow:
            scrollRequest = ThreadChatScrollRequest(target: .oldest, openingInteraction: openingInteraction)
        case let .questionRow(instanceID):
            scrollRequest = ThreadChatScrollRequest(
                target: .row(ThreadChatProjection.questionRowID(for: instanceID)),
                openingInteraction: openingInteraction
            )
        }
    }

    private func handleBackgroundTimestampRevealChanged(_ value: ThreadChatDragValue) {
        guard let offset = ThreadChatTimestampRevealResolver.clampedRevealOffset(
            horizontal: value.translation.width,
            vertical: value.translation.height
        ) else { return }
        timestampReveal.offset = offset
    }

    private func handleBackgroundTimestampRevealEnded(_ value: ThreadChatDragValue) {
        handleBackgroundTimestampRevealChanged(value)
        guard timestampReveal.offset != 0 else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) {
            timestampReveal.offset = 0
        }
    }
}
