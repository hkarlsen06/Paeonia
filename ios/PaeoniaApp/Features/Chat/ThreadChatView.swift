import AppIntents
import ExyteChat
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
/// The chat follows Tidex's friends chat: the same ExyteChat setup, row gestures
/// (swipe to reply, swipe left for times, swipe right to go back), long-press menu
/// with reactions, and a composer of its own. The rows come
/// from a cached `ThreadChatProjection`, and ExyteChat redraws only rows whose content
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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.threadChatContext) private var chatContext
    @Environment(\.dailyRevealMorph) private var revealMorph
    @State private var isVisible = false
    @State var composerHeight: CGFloat = 0
    @State private var mediaViewer: PaeoniaImageViewerSelection?
    /// The partner's view-once message open in its viewer.
    @State private var viewOnceMessage: ThreadChatMessage?
    @State private var isShowingViewOnceCamera = false
    @State private var projectionStore = ThreadChatProjectionStore()
    @State private var timestampReveal = ThreadChatTimestampReveal()
    @State private var highlightedRowID: String?
    /// Where the list scrolls next. Nil keeps the list where it is.
    @State private var scrollTarget: ScrollToParams?
    @State private var isAwayFromNewest = false
    @State private var didApplyOpeningScroll = false
    /// The page opened before the server's list of days arrived, so it scrolls once more
    /// when the list does.
    @State private var openedWithoutRounds = false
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
        Group {
            if viewModel.isChatAvailable {
                chat
            } else {
                waitingPage
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { viewportFrame = $0 }
        // Only while on screen, because a chat left open on another tab must not lift the banner,
        // the call bubble or the partner's avatar on this one.
        .preference(
            key: PaeoniaBannerBottomEdgeKey.self,
            value: isVisible && viewModel.isChatAvailable && composerHeight > 0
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
            await viewModel.load()
            await viewModel.observeLiveUpdates()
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
        .task(id: viewModel.expandedGameResultIDs) {
            await viewModel.observeExpandedGameResults()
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
        .onChange(of: viewModel.notice) { _, notice in showBanner(for: notice) }
        .onChange(of: viewModel.hasReadStore) { applyOpeningScroll() }
        .onChange(of: viewModel.focusedGameResultID, initial: true) { _, id in
            if let id {
                scrollTarget = ScrollToParams(messageID: ThreadChatProjection.gameResultRowID(id), position: .middle)
            }
        }
        .onChange(of: viewModel.hasLoadedRounds) { applyOpeningScroll() }
        .onChange(of: revealStartsPlaying, initial: true) { finishRevealAfterItPlays() }
        .paeoniaImageViewer(selection: $mediaViewer)
        .modifier(ThreadChatViewOnceCovers(
            viewModel: viewModel, openedMessage: $viewOnceMessage, isShowingCamera: $isShowingViewOnceCamera,
            onSent: scrollToNewest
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

    private var projection: ThreadChatProjection {
        projectionStore.projection(for: projectionInput)
    }

    // MARK: - Chat

    private var chat: some View {
        let projection = projection
        return ChatView(
            messages: projection.highlighting(highlightedRowID, revealing: revealingRowID),
            chatType: .conversation,
            replyMode: .quote,
            // The composer sends by itself.
            didSendMessage: { _ in },
            messageBuilder: { params in
                if let row = projection.rowsByID[params.message.id] {
                    messageRow(row, messageFrame: params.messageFrame)
                }
            },
            inputViewBuilder: { params in
                ThreadChatComposer(
                    text: params.text,
                    replyPreview: replyPreview,
                    editingMessage: viewModel.editTarget,
                    focusRequest: viewModel.composerFocusRequest,
                    onCancelReply: viewModel.cancelReply,
                    onCancelEdit: viewModel.cancelEdit,
                    onSaveEdit: { await viewModel.saveEdit($0) },
                    onSendText: { await showingNewest(after: viewModel.send($0)) },
                    onSendAttachments: { await showingNewest(after: viewModel.send($0, attachments: $1)) },
                    onSendVoice: {
                        await showingNewest(after: viewModel.sendVoice(fileURL: $0, durationMs: $1, transcript: $2))
                    },
                    beginVoiceDraft: { viewModel.beginVoiceDraftEditing() },
                    beginAttachmentDraft: { viewModel.beginAttachmentDraftEditing() },
                    onTextChanged: viewModel.draftChanged,
                    onOpenViewOnceCamera: viewModel.canSendViewOnce
                        // The composer slides in from the right by itself (`StoryComposerView`).
                        ? { withoutCoverSlide { isShowingViewOnceCamera = true } } : nil
                )
                .chatDraftFromSiri(viewModel: viewModel, text: params.text)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
            },
            messageMenuAction: handleMenuAction
        )
        .onMessageReaction(
            didReactTo: { message, reaction in
                guard case let .emoji(emoji) = reaction.type,
                      let item = reactableItem(projection.rowsByID[message.id])
                else { return }
                react(emoji, to: item)
            },
            canReactTo: { reactableItem(projection.rowsByID[$0.id]) != nil },
            availableReactionsFor: { _ in ReactionPalette.shared.emojis.map(ReactionType.emoji) },
            allowEmojiSearchFor: { reactableItem(projection.rowsByID[$0.id]) != nil },
            shouldShowOverviewFor: { _ in false }
        )
        .localization(chatLocalization)
        .showDateHeaders(true)
        .dateHeaderBuilder { ThreadChatDateSeparator(date: $0) }
        .appliesFocusModifierToCustomInputView(false)
        .animateMessageUpdates(false)
        .betweenListAndInputViewBuilder { Color.clear.frame(height: 0) }
        .showMessageTimeView(false)
        .showMessageMenuOnLongPress(true)
        .showScrollToBottomButton(false)
        .setAvailableInputs([.text])
        .keyboardDismissMode(.interactive)
        .contentInsets(bottom: Self.bottomComposerClearance)
        .scrollTo(scrollTarget)
        // The list is upside down, so the offset is the distance from the newest message.
        .onContentOffsetChange { offset in
            let isAway = offset > Self.scrollToNewestThreshold
            if isAway != isAwayFromNewest { isAwayFromNewest = isAway }
        }
        // Older messages load before the list reaches its top, behind an empty row, so a fast
        // scroll keeps going while they arrive. A request during a load would return at once
        // and leave the list waiting for a new drag before it asks again.
        .enableLoadMoreOlderMessages(
            triggerType: .pixels(Self.olderMessagesLoadDistance),
            hasMoreToLoad: viewModel.hasOlderMessages && !viewModel.isLoadingOlderMessages,
            handleClosure: { await viewModel.loadOlderMessages() },
            loadingIndicatorBuilder: { EmptyView() }
        )
        .chatTheme(chatTheme)
        .overlay { chatEmptyState }
        .overlay {
            ZStack {
                ThreadChatNavigationGestureBridge { close() }
                ThreadChatTimestampRevealGestureBridge(
                    isEnabled: true,
                    onChanged: handleBackgroundTimestampRevealChanged,
                    onEnded: handleBackgroundTimestampRevealEnded
                )
            }
            .allowsHitTesting(false)
        }
        // In the middle, because the partner's avatar and the call bubble rest at the edges.
        .overlay(alignment: .bottom) { scrollToNewestButton }
        .onAppear { applyOpeningScroll() }
    }

    private var messageViewport: CGRect {
        CGRect(
            x: viewportFrame.minX, y: viewportFrame.minY, width: viewportFrame.width,
            height: max(0, viewportFrame.height - (viewModel.isChatAvailable ? composerHeight : 0))
        )
    }

    private func messageRow(_ row: ThreadChatRow, messageFrame: Binding<CGRect>?) -> some View {
        let reactable = reactableItem(row)
        return ThreadChatMessageRow(
            row: row,
            participants: viewModel.participants,
            isHighlighted: row.id == highlightedRowID,
            isRevealing: row.id == revealingRowID,
            revealMoments: revealMoments,
            onReply: replyAction(for: row),
            onReact: reactable.map { item in { (emoji: String) in react(emoji, to: item) } },
            ownReaction: reactable.flatMap { viewModel.ownReaction(to: $0) },
            reactionChoices: ReactionPalette.shared.emojis,
            onRetry: { retry(row.message) },
            onTapQuoted: jumpToMessage,
            onOpenAttachment: openAttachment,
            onOpenViewOnce: { viewOnceMessage = $0 },
            onOpenHeader: onOpenHeader,
            onToggleGameResult: { reference in Task { await viewModel.toggleGameResult(reference) } },
            onToggleGameRun: { viewModel.toggleGameRun($0) },
            onReplyGameResult: { viewModel.setReplyTarget($0) },
            onReloadGameResult: { reference in Task { await viewModel.loadGameResult(reference.source) } },
            timestampReveal: timestampReveal,
            messageFrame: messageFrame
        )
        // ExyteChat's rows don't see the page's environment, so the rows the answer
        // screen morphs into get it here, and the revealing answer waits for the morph.
        .environment(\.dailyRevealMorph, morphRowIDs.contains(row.id) ? revealMorph : nil)
        .environment(\.dailyRevealHold, row.id == revealingRowID ? revealMorph?.morph : nil)
        .modifier(ThreadChatReadVisibility(viewport: readViewport) { visible in
            if let message = row.message, message.id == viewModel.newestDeliveredMessage?.id {
                viewModel.setNewestMessageVisible(visible)
            }
            if let answer = row.answer, !row.isCurrentUser {
                viewModel.setPartnerAnswerVisible(answer.answerID, isVisible: visible)
            }
        })
        .appEntityIdentifier(row.message.flatMap { message in
            message.isDeleted ? nil : EntityIdentifier(for: ChatMessageEntity.self, identifier: message.id)
        })
        .id(row.id)
    }

    // MARK: - Waiting

    /// The page before any day has both answers revealed: the question, your answer, and
    /// who the chat is waiting for. It uses the same rows as the chat.
    private var waitingPage: some View {
        let projection = projection
        return ScrollView {
            VStack(spacing: 0) {
                ForEach(projection.exyteMessages, id: \.id) { message in
                    if let row = projection.rowsByID[message.id] {
                        messageRow(row, messageFrame: nil)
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

    private func showBanner(for notice: ThreadChatViewModel.Notice?) {
        guard let notice else { return }
        bannerCenter.show(
            .error(
                title: String(localized: notice.title),
                message: String(localized: notice.message)
            )
        )
        viewModel.dismissNotice()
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

    // swiftlint:disable:next cyclomatic_complexity
    private func handleMenuAction(
        _ action: ThreadChatMenuAction,
        _: (ExyteChat.Message, DefaultMessageMenuAction) -> Void,
        _ message: ExyteChat.Message
    ) {
        guard let row = projection.rowsByID[message.id] else { return }
        switch action {
        case .reply:
            startReply(to: row)
        case .edit:
            if let target = row.message { viewModel.startEditing(target) }
        case .copy:
            UIPasteboard.general.string = message.text
        case .delete:
            if let target = row.message { viewModel.askToDelete(target) }
        case .report:
            report(row)
        case .saveToChat:
            if let target = row.message { Task { await viewModel.act(.save, on: target) } }
        case .favorite, .unfavorite:
            toggleFavorite(of: row)
        }
    }

    private func startReply(to row: ThreadChatRow) {
        if let target = row.message {
            viewModel.setReplyTarget(target)
        } else if let answer = row.answer {
            viewModel.setReplyTarget(answer)
        }
    }

    private func report(_ row: ThreadChatRow) {
        switch row.kind {
        case let .answer(answer, _):
            onReport?(.dailyAnswer(answerID: answer.answerID))
        case let .message(target):
            onReport?(.threadMessage(messageID: target.id))
        case .question, .partnerChoiceMatch, .waiting, .subjectHeader, .note, .typing, .pendingAnswer, .gameResult,
             .gameResultRun:
            break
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
        scrollTarget = nil
        Task { @MainActor in
            scrollTarget = ScrollToParams(messageID: rowID, position: .middle)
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

    /// Cleared first, so a second tap scrolls again even though the target is the same.
    private func scrollToNewest() {
        scrollTarget = nil
        Task { @MainActor in scrollTarget = ScrollToParams(.newestMessage) }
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
        guard viewModel.hasReadStore else { return }
        if !didApplyOpeningScroll {
            didApplyOpeningScroll = true
            openedWithoutRounds = !viewModel.hasLoadedRounds
        } else if openedWithoutRounds, viewModel.hasLoadedRounds {
            openedWithoutRounds = false
        } else {
            return
        }
        resumeReadVisibility()
        switch viewModel.openingScroll {
        case .newestMessage:
            break
        case .oldestRow:
            scrollTarget = ScrollToParams(.oldestMessage)
        case let .questionRow(instanceID):
            scrollTarget = ScrollToParams(
                messageID: ThreadChatProjection.questionRowID(for: instanceID),
                position: .middle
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
