import Foundation

/// Today's exchange on the question card on Us.
extension DailyChallengeViewModel {
    /// What the card can show for today's question, or nil while there is nothing it may show.
    /// `homeCardState` leaves it out once this person has hidden it.
    func exchange(for question: DailyChallengeQuestion) -> DailyQuestionExchange? {
        DailyQuestionExchange(
            question: question, participants: participants, seen: seenPartnerAnswerIDs,
            chat: exchangeChat(for: question)
        )
    }

    private func exchangeChat(for question: DailyChallengeQuestion) -> DailyQuestionExchange.Chat {
        let chat = todayChat?.question?.id == question.id ? todayChat : nil
        return DailyQuestionExchange.Chat(
            summary: threadSummary(for: question.questionID),
            isUnread: hasUnreadChat(for: question.questionID),
            messages: chat?.messages ?? [],
            reactions: chat?.chatReactions ?? [:]
        )
    }

    /// If the person hid a day, wait until we can tell which chat it was.
    var isWaitingForExchangePrivacy: Bool {
        isReadingHiddenExchange || (hiddenExchangeID != nil && !hasResolvedTodayState && snapshot.todayQuestion == nil)
    }

    /// The unread chats with a card of their own on Us. Today's leaves the list only while the
    /// question card says that the message came, so an unread message always shows somewhere.
    var unreadChatsOnHome: [ThreadChatSummary] {
        guard !isWaitingForExchangePrivacy else { return [] }
        let state = homeCardState
        let isOnCard = state.exchange?.hasUnreadMessage ?? state.hiddenExchange?.hasUnreadMessage
            // An answer that has not been opened leads to the same chat.
            ?? (state.kind == .complete && state.completeFollowUp == .bothAnswered && !state.isOwnAnswerUnsent)
        guard isOnCard, let today = snapshot.todayQuestion?.questionID else { return unreadDailyChats }
        return unreadDailyChats.filter { $0.questionID != today }
    }

    /// Takes today's words off Us until the next question. It is kept on this phone only: the
    /// server, the partner and the statistics don't hear of it.
    func hideTodayExchange() {
        guard let currentUserID, let today = snapshot.todayQuestion, exchange(for: today) != nil else { return }
        hiddenExchangeID = today.id
        shownAgainExchangeID = nil
        exchangeHiding = Task { [chatService, before = exchangeHiding] in
            await before?.value
            await chatService.hideExchange(ownerUserID: currentUserID, instanceID: today.id)
        }
    }

    /// Brings back the words this person hid. Only those: a partner's answer that waits for this person's
    /// own to be sent is not hidden, and stays closed.
    func showTodayExchange() {
        guard let currentUserID, let today = snapshot.todayQuestion, homeCardState.hiddenExchange != nil
        else { return }
        hiddenExchangeID = nil
        shownAgainExchangeID = today.id
        exchangeHiding = Task { [chatService, before = exchangeHiding] in
            await before?.value
            await chatService.showExchange(ownerUserID: currentUserID, instanceID: today.id)
        }
    }

    /// The words stand on Us, and with them the line about hiding them if this is the first day they do.
    /// Remembering the day keeps the line there until the next question and never brings it back.
    func hidingTipShown() {
        guard let currentUserID, let today = snapshot.todayQuestion,
              hidingTipExchangeID == nil, homeCardState.showsHidingTip
        else { return }
        hidingTipExchangeID = today.id
        let chatService = chatService
        Task { await chatService.saveHidingTip(ownerUserID: currentUserID, instanceID: today.id) }
    }

    /// What this phone's store says is hidden. It never changes today's words: a read from before the tap
    /// can still name an earlier question, or say that the words this person brought back are hidden.
    func applyHiddenExchange(_ read: UUID?) {
        if let read, read == shownAgainExchangeID { return }
        if let hiddenExchangeID, hiddenExchangeID == snapshot.todayQuestion?.id { return }
        hiddenExchangeID = read ?? hiddenExchangeID
    }

    /// `summary` is the chat whose words this person hid, so a banner says only that a message came.
    func hidesWords(of summary: ThreadChatSummary) -> Bool {
        guard let questionID = summary.questionID, summary.topicKey == nil else { return false }
        if isWaitingForExchangePrivacy { return true }
        guard let today = snapshot.todayQuestion else { return false }
        return hiddenExchangeID == today.id && questionID == today.questionID
    }

    /// Reads this phone's copy of today's chat, for the reactions and for what this person wrote.
    /// It marks nothing as read, because only a chat on screen does.
    func readTodayChat() async {
        guard let today = snapshot.todayQuestion, today.hasRevealedPartnerAnswer, !today.isTopicQuestion else {
            if todayChat != nil { todayChat = nil }
            return
        }
        let chat = [preparedChat, todayChat].compactMap(\.self).first { $0.question?.id == today.id }
            ?? newChatViewModel(question: today, focusesNewest: false)
        chat.refreshQuestion(today)
        chat.refreshParticipants(participants)
        let userID = currentUserID
        await chat.prepare()
        guard currentUserID == userID, snapshot.todayQuestion?.id == today.id, todayChat !== chat,
              // A page opened meanwhile, so its chat is the one to show.
              preparedChat?.question?.id != today.id || preparedChat === chat
        else { return }
        todayChat = chat
    }

    /// Asks the server once for today's answers and their reactions. No feed follows them outside
    /// the chat, so the partner's reaction shows on Us only after this. Us calls it whenever it
    /// comes into view, and it asks at most once a minute. Hidden words need nothing new.
    func refreshTodayChat(now: Date = Date()) async {
        guard let today = snapshot.todayQuestion, homeCardState.exchange != nil,
              todayChatRefreshedAt.map({ now.timeIntervalSince($0) >= 60 }) ?? true
        else { return }
        todayChatRefreshedAt = now
        await fetchMissingMessages(today)
        await fetchTodayRounds(today)
    }

    /// The chat over Us closed, and its feed with it. A reaction given just before is kept on this
    /// phone only by a read, so this lets it reach the server and then reads once.
    func keepReactionsFromClosedChat() async {
        guard let today = snapshot.todayQuestion, homeCardState.exchange != nil else { return }
        await todayChat?.reactionEditor.finishSending()
        await fetchTodayRounds(today)
    }

    /// The chat was read or written on another device, so this phone doesn't know whether this
    /// person has written back. Rare, since opening the chat here keeps its messages. The newest
    /// page is enough to know, and opening the chat reads the rest.
    private func fetchMissingMessages(_ today: DailyChallengeQuestion) async {
        let chat = exchangeChat(for: today)
        guard let currentUserID, let threadID = chat.summary?.threadID,
              chat.lacksEarlierMessages(since: today.latestAnswerDate, me: currentUserID)
        else { return }
        _ = try? await chatService.refreshNewestMessages(
            ownerUserID: currentUserID, subjectID: today.questionID, threadID: threadID
        )
    }

    private func fetchTodayRounds(_ today: DailyChallengeQuestion) async {
        guard let currentUserID else { return }
        // Best effort. The card keeps what this phone has.
        _ = try? await chatService.refreshRounds(
            ownerUserID: currentUserID, coupleID: today.coupleID, questionID: today.questionID
        )
        await readTodayChat()
    }
}
