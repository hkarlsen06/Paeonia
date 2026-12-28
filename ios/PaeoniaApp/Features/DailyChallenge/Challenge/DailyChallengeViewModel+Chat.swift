import Foundation

extension DailyChallengeViewModel {
    /// Builds the view model for the earlier days on the Questions tab, sharing this
    /// screen's service and current identity.
    func makeHistoryViewModel() -> DailyChallengeHistoryViewModel {
        DailyChallengeHistoryViewModel(
            service: service, currentUserID: currentUserID,
            readRounds: { [chatService, currentUserID] question in
                guard let currentUserID else { return nil }
                return try? await chatService.refreshRounds(
                    ownerUserID: currentUserID, coupleID: question.coupleID, questionID: question.questionID
                )?.rounds()
            }
        )
    }

    /// Reads a question's chat before its screen opens, so the screen's first frame
    /// is complete. Callers await this, then open the screen. The page scrolls to
    /// `question`'s day, or to the question's newest day when `focusesNewest` is set.
    /// A partner answer the user hasn't seen yet plays its reveal.
    func prepareChat(for question: DailyChallengeQuestion, focusesNewest: Bool = false) async {
        let chat = newChatViewModel(question: question, focusesNewest: focusesNewest)
        chat.revealsPartnerAnswer = hasNewPartnerAnswer(question)
        let roundsWereJustRead = questionWithFreshRounds == question.questionID
        if roundsWereJustRead { questionWithFreshRounds = nil }
        await chat.prepare(roundsWereJustRead: roundsWereJustRead)
        preparedChat = chat
        if todayChat != nil, question.id == snapshot.todayQuestion?.id { todayChat = chat }
    }

    /// The chat prepared for `question`, with the focus it was prepared with.
    func makeChatViewModel(question: DailyChallengeQuestion) -> ThreadChatViewModel {
        if let preparedChat, preparedChat.question?.id == question.id {
            return preparedChat
        }
        return newChatViewModel(question: question, focusesNewest: false)
    }

    func newChatViewModel(question: DailyChallengeQuestion, focusesNewest: Bool) -> ThreadChatViewModel {
        ThreadChatViewModel(
            question: question,
            participants: participants,
            focusesNewest: focusesNewest,
            service: chatService,
            operationProvider: operationProvider,
            // The thread summaries live feed keeps previews current. A one-shot
            // summaries read here could replace them with an older list.
            syncAfterLocalChange: { [weak self] in
                await self?.localChangeSyncHandler?()
            }
        )
    }

    /// A couple has one chat per question, so every day of a question shares its preview.
    func threadPreview(for questionID: UUID) -> String? {
        threadSummariesByQuestionID[questionID]?.lastMessagePreview
    }

    func threadSummary(for questionID: UUID) -> ThreadChatSummary? {
        threadSummariesByQuestionID[questionID]
    }

    func conversationPreview(for question: DailyChallengeQuestion) -> DailyRowPreview? {
        let answerPreview = question.answerPreview(
            participants: participants, seen: seenPartnerAnswerIDs,
            hasUnreadChat: question.isChatAvailable && hasUnreadChat(for: question.questionID)
        )
        if question.isChatAvailable, let summary = threadSummary(for: question.questionID),
           let preview = summary.lastMessagePreview,
           (summary.lastMessageAt ?? .distantPast) >= question.latestAnswerDate
            || answerPreview == nil {
            let isOwn = summary.lastMessageSenderUserID == participants.currentUserID
            return DailyRowPreview(
                isOwn: isOwn, sender: isOwn ? String(localized: .chatsCoupleChatYou) : participants.partnerName,
                body: preview, isSealed: false,
                status: participants.currentUserID.flatMap {
                    summary.status(for: $0, isUnread: hasUnreadChat(for: question.questionID))
                }
            )
        }
        return answerPreview
    }

    func hasUnreadChat(for questionID: UUID) -> Bool {
        guard let summary = threadSummariesByQuestionID[questionID], let currentUserID else { return false }
        return summary.isUnread(by: currentUserID, readThrough: chatReadMarks[summary.threadID])
    }

    /// The user can read the partner's answer and hasn't seen it yet.
    func hasNewPartnerAnswer(_ question: DailyChallengeQuestion) -> Bool {
        question.hasNewPartnerAnswer(seen: seenPartnerAnswerIDs)
    }

    /// The user saw the partner's answer outside its chat, turned over in a live round. It counts
    /// as opening the chat: the question stops waiting here and in Topics, and the server hears
    /// through `uploadSeenPartnerAnswers`, so it sends no "new answers" push about it.
    func markPartnerAnswerSeen(_ question: DailyChallengeQuestion) {
        guard let currentUserID, hasNewPartnerAnswer(question) else { return }
        let chatService = chatService
        Task { await chatService.markPartnerAnswerSeen(ownerUserID: currentUserID, instanceID: question.id) }
    }

    /// Sends answers seen on this phone that the server doesn't know about yet. Runs
    /// whenever the questions or the seen list change, so one that failed offline is
    /// sent again once a live update arrives. The server keeps the first time it heard.
    func uploadSeenPartnerAnswers() {
        let pending = (snapshot.questions + topicQuestions.values).filter {
            seenPartnerAnswerIDs.contains($0.id) && $0.hasRevealedPartnerAnswer && $0.partnerAnswerSeenAt == nil
                && !seenAnswerUploads.contains($0.id)
        }
        for question in pending {
            seenAnswerUploads.insert(question.id)
            let chatService = chatService
            Task { @MainActor [weak self] in
                await chatService.markPartnerAnswerSeenOnServer(instanceID: question.id)
                self?.seenAnswerUploads.remove(question.id)
            }
        }
    }

    /// Something from the partner the user hasn't seen yet: a new answer or a chat message.
    func hasNewFromPartner(_ question: DailyChallengeQuestion) -> Bool {
        hasNewPartnerAnswer(question) || (question.isChatAvailable && hasUnreadChat(for: question.questionID))
    }

    func attentionDate(for question: DailyChallengeQuestion) -> Date? {
        let unreadAt = hasUnreadChat(for: question.questionID)
            ? threadSummariesByQuestionID[question.questionID]?.lastMessageAt : nil
        return question.attentionDate(seen: seenPartnerAnswerIDs, unreadMessageAt: unreadAt)
    }

    /// Chats with a partner message the user has not opened yet, newest first.
    var unreadChats: [ThreadChatSummary] {
        guard let currentUserID else { return [] }
        return threadSummariesByQuestionID.values
            .filter { $0.isUnread(by: currentUserID, readThrough: chatReadMarks[$0.threadID]) }
            .sorted { ($0.lastMessageAt ?? .distantPast) > ($1.lastMessageAt ?? .distantPast) }
    }

    /// The question text for a chat, when today's questions include it.
    func questionPrompt(for questionID: UUID) -> String? {
        snapshot.questions.first(where: { $0.questionID == questionID })?.prompt
    }

    /// Chats with a partner message the user has not opened yet, from daily questions
    /// only. Home and other shared screens list these. Topic chats show on the Topics card.
    var unreadDailyChats: [ThreadChatSummary] {
        unreadChats.filter { $0.topicKey == nil }
    }

    /// Today's copy of a question opened earlier, so an open page sees the partner's
    /// answer arrive. Older questions are not in today's snapshot and stay as they were.
    func latestQuestion(_ question: DailyChallengeQuestion) -> DailyChallengeQuestion {
        knownQuestion(question.id) ?? question
    }

    /// The question's newest day the user can open a chat from, to open the question's
    /// chat when only the question is known: from a message, a notification, or the Home
    /// card. Today's questions come first, then the question's earlier days.
    func questionForChat(questionID: UUID, coupleID: UUID?) async -> DailyChallengeQuestion? {
        func newest(in questions: [DailyChallengeQuestion]) -> DailyChallengeQuestion? {
            questions
                .filter { $0.questionID == questionID && $0.isChatAvailable }
                .max { ($0.startsAt, $0.id.uuidString) < ($1.startsAt, $1.id.uuidString) }
        }
        if let question = newest(in: snapshot.questions) { return question }
        // A topic question has no daily days. Its topic is read instead.
        guard threadSummary(for: questionID)?.topicKey == nil else { return nil }
        return await answeredDailyRound(questionID: questionID, coupleID: coupleID, choosing: newest)
    }

    /// The day with this instance id, to open the question's chat on that day. `questionID` is
    /// nil when the server didn't name the question.
    func questionForChat(instanceID: UUID, questionID: UUID?, coupleID: UUID?) async -> DailyChallengeQuestion? {
        if let question = knownQuestion(instanceID), question.isChatAvailable {
            return question
        }
        return await answeredDailyRound(questionID: questionID, coupleID: coupleID) { questions in
            questions.first { $0.id == instanceID && $0.isChatAvailable }
        }
    }

    /// The day `choose` picks from those the user answered of one daily question. They come from
    /// the same read the question's chat shows, so the chat that opens next doesn't ask for them
    /// again. The whole question history grows with every day together, so it is read only when
    /// the question or the couple isn't known. Nil when the read fails.
    private func answeredDailyRound(
        questionID: UUID?,
        coupleID: UUID?,
        choosing choose: ([DailyChallengeQuestion]) -> DailyChallengeQuestion?
    ) async -> DailyChallengeQuestion? {
        guard let currentUserID else { return nil }
        do {
            if let questionID, let coupleID, let row = try await chatService.refreshRounds(
                ownerUserID: currentUserID, coupleID: coupleID, questionID: questionID
            ) {
                let question = choose(row.rounds().filter { $0.hasOwnAnswer && $0.topicKey == nil })
                // Only a chat that opens now may skip its own read.
                if question != nil { questionWithFreshRounds = questionID }
                return question
            }
            return choose(try await service.loadHistory(currentUserID: currentUserID))
        } catch {
            return nil
        }
    }
}
