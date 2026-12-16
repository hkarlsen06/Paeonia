import SwiftUI

extension PresenceCallout {
    /// A message says where it was written, above the message itself, and a notification its title.
    /// The partner's notification arrives in words already, so every case is a plain string.
    var title: String {
        switch self {
        case let .message(message): String(localized: AppPlace.chatting(in: message.chat))
        case .leftApp: String(localized: .presenceStatusLeftApp)
        case .startedSharingLocation: String(localized: .presenceStatusStartedSharingLocation)
        case let .typing(chat): String(localized: Self.typing(in: chat))
        case let .update(update): update.title ?? update.message
        case .game(_, .yourTurn): String(localized: .presenceNoticeGameYourTurn)
        case let .game(kind, .ended): String(localized: kind.name)
        case let .together(notice): notice.title
        }
    }

    /// The message, a notification's text under its title, or the game and how it ended. A turn
    /// reads like the game's Live Activity on the Lock Screen.
    func detail(partnerName: String) -> String? {
        switch self {
        case let .message(message): message.preview
        case .leftApp, .typing, .together, .startedSharingLocation: nil
        case let .update(update): update.title == nil ? nil : update.message
        case let .game(kind, .yourTurn):
            String(localized: .presenceNoticeGameWith(String(localized: kind.name), partnerName))
        case .game(_, .ended(.me)): String(localized: .boardGamesTurnYouWon)
        case .game(_, .ended(.partner)): String(localized: .boardGamesTurnPartnerWon(partnerName))
        case .game(_, .ended(.draw)): String(localized: .boardGamesResultTitleDraw)
        }
    }

    func accessibilityLabel(partnerName: String) -> String {
        switch self {
        case let .message(message):
            String(localized: .presenceNoticeMessageAccessibilityLabel(partnerName, message.preview))
        case let .update(update):
            [update.title, update.message].compactMap(\.self).joined(separator: ". ")
        case .game:
            [title, detail(partnerName: partnerName)].compactMap(\.self).joined(separator: ". ")
        case .leftApp, .typing, .together, .startedSharingLocation:
            title
        }
    }

    private static func typing(in chat: ThreadChatSubject) -> LocalizedStringResource {
        switch chat {
        case .couple: .presenceStatusTypingCouple
        case let .game(game): .presenceStatusTypingGame(String(localized: game.kind.name))
        case .question: .presenceStatusTypingQuestion
        case .memory: .presenceStatusTypingMemory
        case .story: .presenceStatusTypingStory
        }
    }
}

extension CallTogetherNotice {
    /// "Opened today's question", "Opened Travel", "Opened a topic", "Started Travel", "Opened a
    /// memory", "Opened the drawing" or "Opened Games", the way the callout says the partner opened a game.
    var title: String {
        switch together {
        case .question: String(localized: .presenceStatusOpenedTodaysQuestion)
        case .topic: topicTitle.map { String(localized: .presenceStatusOpenedTopic($0)) }
            ?? String(localized: .presenceStatusOpenedATopic)
        case .round: topicTitle.map { String(localized: .presenceStatusStartedTopic($0)) }
            ?? String(localized: .presenceStatusStartedATopic)
        case .memory: String(localized: .presenceStatusOpenedMemory)
        case .drawing: String(localized: .presenceStatusOpenedDrawing)
        case .games: String(localized: .presenceStatusOpenedGames)
        }
    }
}

extension AppPlace {
    /// What VoiceOver says of the partner here: "Playing Mind Meld", "In Just us" or "In Games".
    var status: LocalizedStringResource {
        switch self {
        case let .tab(tab): .presenceStatusInTab(String(localized: tab.title))
        case let .game(kind): .presenceStatusPlaying(String(localized: kind.name))
        case .drawing: .presenceStatusDrawing
        case let .chat(chat): Self.chatting(in: chat)
        case .topic: .presenceStatusTopic
        case .memory: .presenceStatusMemory
        case .round: .presenceStatusRound
        case .todaysQuestion: .presenceStatusTodaysQuestion
        case .call: .presenceStatusCall
        }
    }

    static func chatting(in chat: ThreadChatSubject) -> LocalizedStringResource {
        switch chat {
        case .couple: .presenceStatusChattingCouple
        case let .game(game): .presenceStatusChattingGame(String(localized: game.kind.name))
        case .question: .presenceStatusChattingQuestion
        case .memory: .presenceStatusChattingMemory
        case .story: .presenceStatusChattingStory
        }
    }

    /// The pill's words: "Ludo", "Just us", "Games". A topic or round shows its name only when it is
    /// not private (`topicTitle`).
    func pillTitle(topicTitle: String? = nil) -> String {
        switch self {
        case let .tab(tab): String(localized: tab.title)
        case let .game(kind): String(localized: kind.name)
        case .drawing: String(localized: .presencePlaceDrawing)
        case .chat(.couple): String(localized: .chatsCoupleChatTitle)
        case let .chat(.game(game)): String(localized: .presencePlaceGameChat(String(localized: game.kind.name)))
        case .chat: String(localized: .presencePlaceChat)
        case .topic: topicTitle ?? String(localized: .presencePlaceTopic)
        case .memory: String(localized: .presencePlaceMemory)
        case .round: topicTitle.map { String(localized: .presencePlaceRound($0)) }
            ?? String(localized: .presencePlaceARound)
        case .todaysQuestion: String(localized: .presencePlaceTodaysQuestion)
        case .call: String(localized: .presencePlaceCall)
        }
    }
}

extension PresencePillStatus {
    /// The callout while there is one, otherwise where the partner is, or when they left.
    var headline: String {
        if let callout { return callout.title }
        if let place = presence?.place { return String(localized: place.status) }
        if isAway {
            guard let awaySince else { return String(localized: .presenceStatusAway) }
            let ago = awaySince.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
            return String(localized: .presenceStatusAwaySince(ago))
        }
        return String(localized: .presenceStatusHere)
    }

    /// "Robin is here. Playing Mind Meld", for VoiceOver on the avatar. A notice is announced as it
    /// shows, so an away partner's label only says they are away.
    func accessibilityLabel(partnerName: String) -> LocalizedStringResource {
        if isAway { return .presenceAvatarAccessibilityLabelAway(partnerName) }
        if callout == nil, presence?.place == nil { return .presenceAvatarAccessibilityLabelHere(partnerName) }
        return .presenceAvatarAccessibilityLabel(partnerName, headline)
    }
}
