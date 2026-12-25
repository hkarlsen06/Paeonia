import Foundation

extension DailyChallengeViewModel {
    /// Re-reads the local store when the live feeds write to it, so a partner's
    /// answer, shuffle, or new day and a new message preview appear without a reload.
    /// Outbox changes refresh the "saved, sending" state: an answer that finished
    /// sending, or one the server refused for good and put back in the drafts.
    /// The task ends when the signed-in user changes.
    func observeLiveUpdates(for userID: UUID) {
        liveUpdatesTask = Task { @MainActor [weak self] in
            for await change in LocalStoreChanges.changes(in: .dailyChallenge, .threadChat, .pendingOperations) {
                guard change.ownerUserID == userID else { continue }
                guard let self, self.currentUserID == userID else { return }
                switch change.domain {
                case .dailyChallenge:
                    await self.applyCachedSnapshot(for: userID)
                case .threadChat:
                    let summaries = await self.chatService.cachedThreadSummaries(ownerUserID: userID)
                    let readMarks = await self.chatService.chatReadMarks(ownerUserID: userID)
                    let seenAnswers = await self.chatService.seenPartnerAnswers(ownerUserID: userID)
                    let hidden = await self.chatService.hiddenExchange(ownerUserID: userID)
                    guard self.currentUserID == userID else { return }
                    self.applyThreadSummaries(summaries)
                    self.chatReadMarks = readMarks
                    self.seenPartnerAnswerIDs = seenAnswers
                    self.applyHiddenExchange(hidden)
                    self.uploadSeenPartnerAnswers()
                    await self.readTodayChat()
                case .pendingOperations:
                    self.restoreReturnedDrafts(for: userID)
                    await self.refreshSendingState(keepingSent: true)
                    await self.readTodayChat()
                default:
                    break
                }
            }
        }
    }

    private func applyCachedSnapshot(for userID: UUID) async {
        let snapshotCache = self.snapshotCache
        let cached = await Task.detached(priority: .userInitiated) {
            snapshotCache.load(ownerUserID: userID)
        }.value
        guard currentUserID == userID, let cached else { return }
        // The feed wrote this from a server result, so today's state is known.
        hasResolvedTodayState = true
        apply(cached.loadResult(currentUserID: userID, locale: .current))
        await readTodayChat()
        // A live result often follows a queued answer finishing its send, so the
        // "saved, sending" list is re-read here too, not only on full reloads.
        await refreshSendingState()
    }

    func applyThreadSummaries(_ summaries: [ThreadChatSummary]) {
        // Only question chats. A memory's comments and a story's replies have their own screens.
        threadSummariesByQuestionID = Dictionary(
            summaries.compactMap { summary in summary.questionID.map { ($0, summary) } },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    /// Refreshes the couple's streak from the server. Best-effort: on failure the
    /// last known value is kept.
    func refreshStreak() async {
        do {
            streak = try await service.loadStreak()
            hasLoadedStreak = true
        } catch {
            if !error.isCancellation {
                logFailure("Loading the couple streak failed", error)
            }
        }
    }

    /// Shows a just-restored streak at once, before the server refresh confirms it, so
    /// a failed refresh can't leave the restore offer up after the user paid.
    func applyRestoredStreak(_ count: Int) {
        streak.currentCount = max(streak.currentCount, count)
        streak.longestCount = max(streak.longestCount, count)
        streak.restoreAvailable = false
        streak.restorableCount = 0
        streak.saveDeadline = nil
        streak.restoreDeadline = nil
    }

    /// Sleeps until the active day ends, then drops it and reloads. Online, the live
    /// feed usually brings the new day first; offline this is what stops yesterday's
    /// questions from staying open to answers the server would never accept.
    func scheduleDayEnd() {
        dayEndTask?.cancel()
        dayEndTask = nil
        guard let endsAt = snapshot.currentDayEndsAt, let userID = currentUserID else { return }
        let now = self.now
        dayEndTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, endsAt.timeIntervalSince(now()))))
            guard !Task.isCancelled, let self, self.currentUserID == userID else { return }
            self.endCurrentDayIfNeeded()
            await self.reload()
        }
    }

    /// Drops the active day from the snapshot once it has ended.
    func endCurrentDayIfNeeded() {
        let ended = snapshot.endingCurrentDay(ifEndedBy: now())
        if ended != snapshot {
            snapshot = ended
        }
    }

    /// A refresh can fail after the screen already has a usable, previously-loaded
    /// challenge. Keep that state quietly; the debug log still captures the network
    /// failure, but the user should not see a banner for content that stayed usable.
    var shouldSurfaceLoadFailureNotice: Bool {
        !(hasResolvedTodayState && snapshot.hasAnyQuestions)
    }

    func cancelInFlightReload() {
        reloadTask?.cancel()
        reloadTask = nil
        reloadTaskUserID = nil
    }

    var homeCardState: DailyChallengeCardState {
        // Show loading until today's state first resolves for this user, so the empty
        // initial snapshot never flashes "no challenge" before the load settles.
        // A cached question for today shows immediately; once resolved the card keeps
        // the real, last-known state even while a refresh is in flight, so it never
        // drops back to loading.
        if !hasResolvedTodayState && snapshot.todayQuestion == nil {
            return DailyChallengeCardState(kind: .loading)
        }
        var state = snapshot.homeCardState
        if let todayLoadFailure, snapshot.todayQuestion == nil {
            state.kind = isLoading ? .loading : .loadFailed(todayLoadFailure)
        }
        // A persisted answer completes our part while it sends in the background.
        if let today = snapshot.todayQuestion, isSending(today.id) {
            state.kind = .complete
            state.isOwnAnswerUnsent = true
        }
        if let today = snapshot.todayQuestion, let exchange = exchange(for: today) {
            if hiddenExchangeID == today.id {
                state.hiddenExchange = .init(hasUnreadMessage: hasUnreadChat(for: today.questionID))
            } else {
                state.exchange = exchange
                state.showsHidingTip = hidingTipExchangeID == nil || hidingTipExchangeID == today.id
            }
        }
        return state
    }
}
