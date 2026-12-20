import Foundation

extension ThreadChatViewModel {
    /// Keeps one live observer task per expanded game result without tearing down
    /// already-expanded cards whenever another card toggles.
    func syncExpandedGameResultObservers() {
        guard let ownerID = participants.currentUserID else {
            stopExpandedGameResultObservers()
            return
        }
        let wantedByID = Dictionary(
            uniqueKeysWithValues: gameReferences
                .filter { expandedGameResultIDs.contains($0.id) }
                .map { ($0.id, $0.source) }
        )
        for (id, task) in expandedGameResultTasks where wantedByID[id] == nil {
            task.cancel()
            expandedGameResultTasks[id] = nil
        }
        for (id, source) in wantedByID where expandedGameResultTasks[id] == nil {
            expandedGameResultTasks[id] = Task { @MainActor [weak self, service, coupleID] in
                await self?.loadGameResult(source)
                guard !Task.isCancelled else { return }
                let updates = service.liveGameResultUpdates(
                    ownerUserID: ownerID, coupleID: coupleID, source: source)
                for await _ in updates {
                    guard !Task.isCancelled else { break }
                    let result = await service.cachedGameResult(ownerUserID: ownerID, source: source)
                    self?.applyExpandedGameResult(result, source: source)
                }
            }
        }
    }

    func stopExpandedGameResultObservers() {
        expandedGameResultTasks.values.forEach { $0.cancel() }
        expandedGameResultTasks = [:]
    }

    private func applyExpandedGameResult(_ result: GameConversationResult?, source: GameConversationSource) {
        guard expandedGameResultIDs.contains(source.id) else { return }
        gameResults[source.id] = result
        if result == nil {
            gameResultLoadStates[source.id] = .removed
            gameReferences.removeAll { $0.id == source.id }
            expandedGameResultIDs.remove(source.id)
            if case .gameResult(let target)? = replyTarget, target.source == source { replyTarget = nil }
        }
    }

    var gameResultCards: [GameChatResultCard] {
        gameReferences.map {
            GameChatResultCard(
                reference: $0, result: gameResults[$0.id],
                isExpanded: expandedGameResultIDs.contains($0.id),
                loadState: gameResultLoadStates[$0.id] ?? .loading)
        }
    }

    /// A result opened from history stays reachable even before older pages finish loading.
    func focusGameResult(source: GameConversationSource, result: GameConversationResult?) async {
        guard case .game(let game) = subject, source.kind == game.kind,
            let ownerUserID = participants.currentUserID
        else { return }
        if let result {
            await service.keepGameResult(result, ownerUserID: ownerUserID, source: source)
        }
        // Read common pages until the result is in its real place among messages.
        if !gameReferences.contains(where: { $0.source == source }) {
            try? await service.refreshGameTimeline(ownerUserID: ownerUserID, subject: game)
            await readStore(ownerUserID: ownerUserID)
            while hasOlderMessages && !gameReferences.contains(where: { $0.source == source })
                && !Task.isCancelled
            {
                let previous = gameReferences.count + messages.count
                await loadOlderMessages()
                if previous == gameReferences.count + messages.count { break }
            }
        }
        guard gameReferences.contains(where: { $0.source == source }) else { return }
        // Its run stays open when the person closes the result again.
        expandedGameRunIDs.insert(source.id)
        expandedGameResultIDs.insert(source.id)
        await loadGameResult(source)
        focusedGameResultID = source.id
    }

    func toggleGameResult(_ reference: GameChatResultReference) {
        if expandedGameResultIDs.contains(reference.id) {
            expandedGameResultIDs.remove(reference.id)
        } else {
            expandedGameResultIDs.insert(reference.id)
        }
        syncExpandedGameResultObservers()
    }

    /// Closing a run closes the games opened inside it too, so it folds back to one line.
    func toggleGameRun(_ run: GameChatResultRun) {
        if run.isExpanded {
            let ids = Set(run.results.map(\.reference.id))
            expandedGameRunIDs.subtract(ids)
            expandedGameResultIDs.subtract(ids)
        } else {
            expandedGameRunIDs.insert(run.id)
        }
    }

    func loadGameResult(_ source: GameConversationSource) async {
        guard let ownerUserID = participants.currentUserID else { return }
        if let cached = await service.cachedGameResult(ownerUserID: ownerUserID, source: source) {
            gameResults[source.id] = cached
        }
        gameResultLoadStates[source.id] = .loading
        do {
            let result = try await service.refreshGameResult(
                ownerUserID: ownerUserID, coupleID: coupleID, source: source)
            gameResults[source.id] = result
            if result == nil {
                gameResultLoadStates[source.id] = .removed
                gameReferences.removeAll { $0.source == source }
                if case .gameResult(let target)? = replyTarget, target.source == source {
                    replyTarget = nil
                }
            }
        } catch {
            if !error.isCancellation {
                gameResultLoadStates[source.id] = PaeoniaFailure(error) == .offline ? .offline : .failed
            }
        }
    }

    func setReplyTarget(_ reference: GameChatResultReference) {
        guard isChatAvailable, editTarget == nil, gameReferences.contains(reference) else { return }
        replyTarget = .gameResult(reference)
        composerFocusRequest += 1
    }
}

nonisolated struct GameChatResultCard: Hashable, Sendable {
    enum Part {
        case heading, details
    }

    let reference: GameChatResultReference
    let result: GameConversationResult?
    let isExpanded: Bool
    let loadState: GameConversationLoadState

    /// A spinner belongs in the heading. Only add a row when there is a
    /// result or a recovery action to show, so the list grows just once.
    var isLoading: Bool { isExpanded && result == nil && loadState == .loading }
    var showsDetails: Bool { isExpanded && !isLoading }
}

nonisolated struct GameChatResultRun: Hashable, Sendable {
    /// Oldest first, always two or more.
    let results: [GameChatResultCard]
    let isExpanded: Bool

    var id: UUID { results[0].reference.id }
}
