#if DEBUG
    import Foundation

    actor InMemoryThreadChatCache: ThreadChatCaching {
        private var storedSummaries: [UUID: [ThreadChatSummary]] = [:]
        private var storedSummaryCursors: [UUID: ThreadSummaryCursor] = [:]
        private var storedMessages: [UUID: [UUID: [ThreadChatMessage]]] = [:]
        private var storedRounds: [UUID: [UUID: DailyQuestionChatRoundsRow]] = [:]
        private var storedGames: [UUID: [UUID: GameConversationResult]] = [:]
        private var storedTimelines: [UUID: [UUID: GameChatTimeline]] = [:]
        private var generation = 0
        private var discards = 0
        private var fetchOrder = ThreadChatFetchOrder()
        private var storedReadMarks: [UUID: [UUID: ThreadChatMessageCursor]] = [:]
        private var seenAnswers: [UUID: Set<UUID>] = [:]
        private var hiddenExchanges: [UUID: UUID]
        private var hidingTips: [UUID: UUID]

        init(hiddenExchanges: [UUID: UUID] = [:], hidingTips: [UUID: UUID] = [:]) {
            self.hiddenExchanges = hiddenExchanges
            self.hidingTips = hidingTips
        }

        func readMarks(ownerUserID: UUID) -> [UUID: ThreadChatMessageCursor] {
            storedReadMarks[ownerUserID] ?? [:]
        }

        func markRead(ownerUserID: UUID, threadID: UUID, through cursor: ThreadChatMessageCursor) -> Bool {
            if let current = storedReadMarks[ownerUserID]?[threadID], current >= cursor { return false }
            storedReadMarks[ownerUserID, default: [:]][threadID] = cursor
            return true
        }

        func seenPartnerAnswers(ownerUserID: UUID) -> Set<UUID> { seenAnswers[ownerUserID] ?? [] }

        func markPartnerAnswerSeen(ownerUserID: UUID, instanceID: UUID) -> Bool {
            seenAnswers[ownerUserID, default: []].insert(instanceID).inserted
        }

        func hiddenExchange(ownerUserID: UUID) -> UUID? { hiddenExchanges[ownerUserID] }

        func hideExchange(ownerUserID: UUID, instanceID: UUID) { hiddenExchanges[ownerUserID] = instanceID }

        func hidingTipExchange(ownerUserID: UUID) -> UUID? { hidingTips[ownerUserID] }

        func saveHidingTip(ownerUserID: UUID, instanceID: UUID) { hidingTips[ownerUserID] = instanceID }

        func updateMediaAlternative(
            _ edit: MediaAlternativeEdit, ownerUserID: UUID, unlessPurgedSince generation: Int
        ) {
            guard generation == self.generation else { return }
            for key in (storedMessages[ownerUserID] ?? [:]).keys {
                storedMessages[ownerUserID]?[key] = storedMessages[ownerUserID]?[key]?.map {
                    $0.applyingMediaAlternative(edit, ownerUserID: ownerUserID)
                }
            }
            for key in (storedTimelines[ownerUserID] ?? [:]).keys {
                guard var timeline = storedTimelines[ownerUserID]?[key] else { continue }
                timeline.messages = timeline.messages.map {
                    $0.applyingMediaAlternative(edit, ownerUserID: ownerUserID)
                }
                storedTimelines[ownerUserID]?[key] = timeline
            }
            if case let .daily(answerID) = edit.target {
                for (key, current) in storedRounds[ownerUserID] ?? [:] {
                    storedRounds[ownerUserID]?[key] = DailyQuestionChatRoundsRow(
                        threadID: current.threadID, questions: current.questions,
                        answerDetails: current.answerDetails.map {
                            $0.applyingMediaAlternative(answerID: answerID, text: edit.text, ownerUserID: ownerUserID)
                        }, reactions: current.reactions
                    )
                }
            }
            LocalStoreChanges.post(.threadChat, ownerUserID: ownerUserID)
        }

        func summaries(ownerUserID: UUID) -> [ThreadChatSummary] {
            storedSummaries[ownerUserID] ?? []
        }

        func messages(ownerUserID: UUID, subjectID: UUID) -> [ThreadChatMessage] {
            storedMessages[ownerUserID]?[subjectID] ?? []
        }

        func unsentMessages(ownerUserID: UUID) -> [ThreadChatMessage] {
            (storedMessages[ownerUserID] ?? [:]).values.flatMap { $0.filter(\.isUnsent) }
        }

        func gameTimeline(ownerUserID: UUID, subjectID: UUID) -> GameChatTimeline? {
            storedTimelines[ownerUserID]?[subjectID]
        }

        @discardableResult
        func saveGameTimeline(_ timeline: GameChatTimeline, ownerUserID: UUID, subjectID: UUID,
                              older: Bool, unlessPurgedSince generation: Int) -> Bool {
            guard generation == self.generation else { return false }
            let merged = storedTimelines[ownerUserID]?[subjectID]?.merging(timeline, older: older) ?? timeline
            storedTimelines[ownerUserID, default: [:]][subjectID] = merged
            saveMessages(merged.messages, ownerUserID: ownerUserID, subjectID: subjectID)
            LocalStoreChanges.post(.threadChat, ownerUserID: ownerUserID)
            return true
        }

        func gameResult(ownerUserID: UUID, subjectID: UUID) -> GameConversationResult? {
            storedGames[ownerUserID]?[subjectID]
        }

        func saveGameResult(
            _ result: GameConversationResult?, ownerUserID: UUID, subjectID: UUID, unlessPurgedSince generation: Int
        ) -> Bool {
            guard generation == self.generation else { return false }
            storedGames[ownerUserID, default: [:]][subjectID] = result
            return true
        }

        func rounds(ownerUserID: UUID, subjectID: UUID) -> DailyQuestionChatRoundsRow? {
            storedRounds[ownerUserID]?[subjectID]
        }

        @discardableResult
        func saveSummaries(_ summaries: [ThreadChatSummary], ownerUserID: UUID) -> Bool {
            let changed = storedSummaries[ownerUserID] != summaries
            storedSummaries[ownerUserID] = summaries
            return changed
        }

        func summaryCursor(ownerUserID: UUID) -> ThreadSummaryCursor? {
            storedSummaryCursors[ownerUserID]
        }

        @discardableResult
        func saveSummaryPage(_ page: ThreadSummaryPage, ownerUserID: UUID, unlessPurgedSince generation: Int) -> Bool {
            guard generation == self.generation else { return false }
            var document = ThreadChatCoreDocument(
                summaries: storedSummaries[ownerUserID] ?? [],
                summaryCursor: storedSummaryCursors[ownerUserID]
            )
            document.apply(page)
            storedSummaryCursors[ownerUserID] = document.summaryCursor
            return saveSummaries(document.summaries, ownerUserID: ownerUserID)
        }

        func saveMessages(
            _ messages: [ThreadChatMessage],
            ownerUserID: UUID,
            subjectID: UUID
        ) {
            let optimistic = storedMessages[ownerUserID]?[subjectID] ?? []
            storedMessages[ownerUserID, default: [:]][subjectID] = ThreadChatMessage.visibleOrdered(
                remote: messages,
                optimistic: optimistic
            )
        }

        func append(_ message: ThreadChatMessage, ownerUserID: UUID) {
            let existing = storedMessages[ownerUserID]?[message.subjectID] ?? []
            if let operationID = message.clientOperationID, existing.contains(where: {
                $0.confirmsLocalSend(message) || ($0.clientOperationID == operationID && $0.delivery != .sending)
            })
            {
                return
            }
            storedMessages[ownerUserID, default: [:]][message.subjectID, default: []].append(message)
        }

        @discardableResult
        func markFailed(ownerUserID: UUID, clientOperationID: UUID) -> Bool {
            guard let subjectIDs = storedMessages[ownerUserID]?.keys else { return false }
            for subjectID in subjectIDs {
                guard
                    let messages = storedMessages[ownerUserID]?[subjectID],
                    let index = messages.firstIndex(where: {
                        $0.clientOperationID == clientOperationID && $0.senderUserID == ownerUserID &&
                            $0.isUnsent && !$0.isDeleted
                    })
                else { continue }
                storedMessages[ownerUserID]?[subjectID]?[index].delivery = .failed
                return true
            }
            return false
        }

        func discardFailed(ownerUserID: UUID, clientOperationID: UUID) {
            discards &+= 1
            guard let subjectIDs = storedMessages[ownerUserID]?.keys else { return }
            for subjectID in Array(subjectIDs) {
                storedMessages[ownerUserID]?[subjectID]?.removeAll {
                    $0.clientOperationID == clientOperationID && $0.delivery == .failed
                }
            }
        }

        func discardUnsent(ownerUserID: UUID, subjectID: UUID, clientOperationID: UUID) {
            discards &+= 1
            storedMessages[ownerUserID]?[subjectID]?.removeAll {
                $0.clientOperationID == clientOperationID && $0.isUnsent
            }
        }

        @discardableResult
        func markDeleted(ownerUserID: UUID, subjectID: UUID, messageID: UUID, at date: Date) -> [UUID] {
            guard
                let index = storedMessages[ownerUserID]?[subjectID]?.firstIndex(where: {
                    $0.id == messageID && !$0.isDeleted
                }), let message = storedMessages[ownerUserID]?[subjectID]?[index]
            else { return [] }
            var gone = message.takenBack
            gone.deletedAt = date
            storedMessages[ownerUserID]?[subjectID]?[index] = gone
            return message.mediaAssetIDs
        }

        @discardableResult
        func markDeletedInAnyChat(ownerUserID: UUID, messageID: UUID, at date: Date) -> [UUID] {
            let subjectIDs = storedMessages[ownerUserID].map { Array($0.keys) } ?? []
            for subjectID in subjectIDs
            where storedMessages[ownerUserID]?[subjectID]?.contains(where: { $0.id == messageID }) == true {
                return markDeleted(ownerUserID: ownerUserID, subjectID: subjectID, messageID: messageID, at: date)
            }
            return []
        }

        func confirm(_ send: ThreadChatConfirmedSend, ownerUserID: UUID) {
            var document = ThreadChatSubjectDocument(messages: storedMessages[ownerUserID]?[send.subject.id] ?? [])
            let includeInSummary = document.storeConfirmedMessage(send)
            storedMessages[ownerUserID, default: [:]][send.subject.id] = document.messages
            guard includeInSummary else { return }
            var core = ThreadChatCoreDocument(summaries: storedSummaries[ownerUserID] ?? [])
            core.updateSummary(for: send)
            storedSummaries[ownerUserID] = core.summaries
        }

        func forgetSeenPartnerAnswers(ownerUserID: UUID) { seenAnswers[ownerUserID] = nil }

        func clearAll() {
            storedReadMarks = [:]
            seenAnswers = [:]
            hiddenExchanges = [:]
            hidingTips = [:]
            generation += 1
            fetchOrder.purge()
            storedSummaries = [:]
            storedSummaryCursors = [:]
            storedMessages = [:]
            storedRounds = [:]
            storedGames = [:]
            storedTimelines = [:]
        }

        func purgeGeneration() -> Int {
            generation
        }

        func recoveryGeneration() -> Int { generation &+ discards }

        func recoverMessage(
            _ content: PendingChatContent, since version: Int, token: LocalPrivacyWriteGuard.Token
        ) -> Bool {
            let owner = content.message.senderUserID
            let key = content.subject.id
            let core = ThreadChatCoreDocument(summaries: storedSummaries[owner] ?? [],
                                              summaryCursor: storedSummaryCursors[owner])
            var document = ThreadChatSubjectDocument(messages: storedMessages[owner]?[key] ?? [])
            guard !Task.isCancelled, version == recoveryGeneration(), LocalPrivacyWriteGuard.shared.isCurrent(token),
                  content.matches(core), content.recover(in: &document) else { return false }
            storedMessages[owner, default: [:]][key] = document.messages
            return true
        }

        func saveSummaries(
            _ summaries: [ThreadChatSummary],
            ownerUserID: UUID,
            unlessPurgedSince generation: Int
        ) -> Bool {
            guard generation == self.generation else { return false }
            saveSummaries(summaries, ownerUserID: ownerUserID)
            return true
        }
    }

    extension InMemoryThreadChatCache {
        func saveLiveMessages(
            _ messages: [ThreadChatMessage],
            ownerUserID: UUID,
            subjectID: UUID,
            unlessPurgedSince generation: Int
        ) -> Bool {
            guard generation == self.generation else { return false }
            fetchOrder.overrideFetches(of: .messages(ownerUserID: ownerUserID, subjectID: subjectID))
            saveMessages(messages, ownerUserID: ownerUserID, subjectID: subjectID)
            return true
        }

        func beginFetch() -> Int {
            fetchOrder.ticket()
        }

        func mergeFetchedMessages(
            _ messages: [ThreadChatMessage],
            ownerUserID: UUID,
            subjectID: UUID,
            ticket: Int
        ) -> Bool {
            guard fetchOrder.acceptFetch(ticket, of: .messages(ownerUserID: ownerUserID, subjectID: subjectID))
            else { return false }
            let cached = self.messages(ownerUserID: ownerUserID, subjectID: subjectID)
            saveMessages(
                ThreadChatMessage.keepingNewerCached(messages, cached: cached),
                ownerUserID: ownerUserID,
                subjectID: subjectID
            )
            return true
        }

        func saveLiveRounds(
            _ rounds: DailyQuestionChatRoundsRow,
            ownerUserID: UUID,
            subjectID: UUID,
            unlessPurgedSince generation: Int
        ) -> Bool {
            guard generation == self.generation else { return false }
            fetchOrder.overrideFetches(of: .rounds(ownerUserID: ownerUserID, subjectID: subjectID))
            storedRounds[ownerUserID, default: [:]][subjectID] = rounds
            return true
        }

        func saveFetchedRounds(
            _ rounds: DailyQuestionChatRoundsRow,
            ownerUserID: UUID,
            subjectID: UUID,
            ticket: Int
        ) -> Bool {
            guard fetchOrder.acceptFetch(ticket, of: .rounds(ownerUserID: ownerUserID, subjectID: subjectID))
            else { return false }
            storedRounds[ownerUserID, default: [:]][subjectID] = rounds
            return true
        }

        @discardableResult
        func updateMessage(
            ownerUserID: UUID,
            subjectID: UUID,
            messageID: UUID,
            _ change: @Sendable (inout ThreadChatMessage) -> Void
        ) -> ThreadChatMessage? {
            guard let index = storedMessages[ownerUserID]?[subjectID]?.firstIndex(where: { $0.id == messageID }),
                  var message = storedMessages[ownerUserID]?[subjectID]?[index]
            else { return nil }
            let before = message
            change(&message)
            storedMessages[ownerUserID]?[subjectID]?[index] = message
            return before
        }
    }

#endif
