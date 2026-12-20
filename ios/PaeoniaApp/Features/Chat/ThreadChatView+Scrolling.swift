import SwiftUI

extension ThreadChatView {
    // MARK: - Reading messages

    var messageViewport: CGRect {
        CGRect(
            x: viewportFrame.minX, y: viewportFrame.minY, width: viewportFrame.width,
            height: max(0, viewportFrame.height - (viewModel.isChatAvailable ? composerHeight : 0))
        )
    }

    func updateReadVisibility(of row: ThreadChatRow, visible: Bool) {
        if let message = row.message, message.id == viewModel.newestDeliveredMessage?.id {
            viewModel.setNewestMessageVisible(visible)
        }
        if let answer = row.answer, !row.isCurrentUser {
            viewModel.setPartnerAnswerVisible(answer.answerID, isVisible: visible)
        }
    }

    func resumeReadVisibility() {
        readViewport.isReady = false
        openingReadTask?.cancel()
        openingReadTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            readViewport.isReady = true
        }
    }

    // MARK: - Opening the conversation

    /// The page opens on the day it was opened from, or on the newest message when people
    /// have written since that day began. The chat is usually read before the screen
    /// opens, so this runs as the list first fills, not after it was shown. A page that
    /// opened before the server's list of days arrived scrolls again when the list does.
    func applyOpeningScroll() {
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

    // MARK: - Finding a message

    /// Tapping a quote scrolls to the message or answer it replies to and lights it up for a moment.
    func jumpToMessage(_ target: ThreadChatItemID) {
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

    /// Centred so the call bubble and partner’s avatar can stay at either edge.
    var scrollToNewestButton: some View {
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
    func showingNewest(after sent: Bool) -> Bool {
        if sent { scrollToNewest() }
        return sent
    }

    func scrollToNewest() {
        scrollRequest = ThreadChatScrollRequest(target: .newest)
    }

    // MARK: - Revealing times

    func handleBackgroundTimestampRevealChanged(_ value: ThreadChatDragValue) {
        guard let offset = ThreadChatTimestampRevealResolver.clampedRevealOffset(
            horizontal: value.translation.width,
            vertical: value.translation.height
        ) else { return }
        timestampReveal.offset = offset
    }

    func handleBackgroundTimestampRevealEnded(_ value: ThreadChatDragValue) {
        handleBackgroundTimestampRevealChanged(value)
        guard timestampReveal.offset != 0 else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) {
            timestampReveal.offset = 0
        }
    }
}
