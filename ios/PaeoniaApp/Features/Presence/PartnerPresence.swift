import SwiftUI

/// Where the partner is while they have Paeonia open, decoded from `appPresence:get_partner_presence`
/// at the boundary.
nonisolated struct PartnerPresence: Equatable, Sendable {
    /// The game screens the partner has open, the one they opened last at the end.
    var games: [GameKind] = []
    /// The partner has the couple's widget drawing open.
    var isDrawing = false
    /// The memory photo the partner has on screen.
    var memoryPhoto: MemoryPhotoPlace?
    /// The chat screen the partner has open.
    var chat: ThreadChatSubject?
    /// The chat the partner types in.
    var typing: ThreadChatSubject?

    /// The game the partner opened last, which the avatar names and Join opens.
    var game: GameKind? { games.last }

    /// This reading with its games in the order the partner opened them. A game still open keeps
    /// its place in `previous`, and a new one goes last.
    func ordered(after previous: PartnerPresence?) -> PartnerPresence {
        let kept = previous?.games.filter(games.contains) ?? []
        var ordered = self
        ordered.games = kept + games.filter { !kept.contains($0) }
        return ordered
    }
}

/// One photo of one memory, on screen in the memory's carousel.
nonisolated struct MemoryPhotoPlace: Equatable, Sendable {
    let memoryID: UUID
    let mediaAssetID: UUID
}

/// One time the partner opened a game's chat while both have Paeonia open, so that game's chat
/// can peek up under the game. `count` grows on each open so opening the same chat again still
/// looks new.
nonisolated struct PartnerGameChatOpen: Equatable, Sendable {
    let kind: GameKind
    let count: Int
}

/// One reading of the presence query: this person's own "Show when I'm here", and the partner while
/// they are in the app and both partners show it.
nonisolated struct PartnerPresenceReading: Equatable, Sendable {
    var showsPresence: Bool
    var partner: PartnerPresence?
}

/// What the model knows of the partner during one run.
nonisolated enum PartnerFeed: Equatable, Sendable {
    /// No reading yet in this run, or the subscription dropped, so nobody can say where the partner is.
    case waiting
    /// The latest reading. Nil while the partner is away or either partner hides their presence.
    case reading(PartnerPresence?)

    var partner: PartnerPresence? {
        if case let .reading(partner) = self { partner } else { nil }
    }
}

/// A partner's new message the avatar shows for a moment in place of a banner.
nonisolated struct PresenceMessageNotice: Equatable, Sendable {
    let messageID: UUID
    let chat: ThreadChatSubject
    let preview: String
}

/// The call that covers the partner's avatar, which decides what the call says in its place.
nonisolated enum PresenceCallCover: Equatable, Sendable {
    case none
    /// The ring pill or the call's bubble. They say which game or drawing the partner opened and
    /// which game they left, and the partner's messages and notifications keep their banners around
    /// them.
    case small
    /// The full call screen, which hides the banners, so it says the partner's messages and
    /// notifications as well.
    case fullScreen
}

/// Something the partner just did that the avatar says for a moment.
nonisolated enum PresenceNotice: Equatable, Sendable {
    case message(PresenceMessageNotice)
    case openedGame(GameKind)
    /// The partner closed a game. Only the call says it, because the avatar's badge already shows
    /// where they are.
    case leftGame(GameKind)
    case openedDrawing
    /// A notification from the partner that arrived while the app is open, such as a letter or a
    /// story.
    case update(PaeoniaForegroundNotice)
    /// A game newly needs this person. Only the full call screen says it, because it covers the game.
    case game(GameKind, GameNeed)
    /// The partner opened something to do together during the call. Only the call says it.
    case together(CallTogetherNotice)

    /// True when the notice tells this person something new. A message must come from a chat they
    /// don't have on screen, and a game the partner opened or left must be one they don't have open,
    /// where the game says it.
    func concerns(_ viewer: PresenceViewerPlace) -> Bool {
        switch self {
        case let .message(message): message.chat != viewer.visibleChat
        case let .openedGame(kind), let .leftGame(kind): kind != viewer.openGame
        case .openedDrawing: !viewer.isDrawing
        case .update, .game, .together: true
        }
    }

    /// False once the partner has left the game or the drawing the notice says they opened, or is
    /// back in the game it says they left.
    func isTrue(of partner: PartnerPresence?) -> Bool {
        switch self {
        case let .openedGame(kind): partner?.games.contains(kind) == true
        case let .leftGame(kind): partner?.games.contains(kind) != true
        case .openedDrawing: partner?.isDrawing == true
        case .message, .update, .game, .together: true
        }
    }

    /// Stays until this person opens it or closes it, or the partner leaves. Other notices go after a
    /// few seconds.
    var lasts: Bool { callout.lasts }

    /// False for a game that needs this person and for what the partner opened from Together. Those
    /// are the game's and the call's news, so they stay when the partner leaves or hides their presence.
    var isAboutPartner: Bool {
        switch self {
        case .game, .together: false
        case .message, .openedGame, .leftGame, .openedDrawing, .update: true
        }
    }

    /// A game that needs this person shows only on the full call screen, which covers the game, so it
    /// goes when the call shrinks.
    var isFullScreenOnly: Bool {
        if case .game = self { true } else { false }
    }

    var callout: PresenceCallout {
        switch self {
        case let .message(message): .message(message)
        case let .openedGame(kind): .openedGame(kind)
        case let .leftGame(kind): .leftGame(kind)
        case .openedDrawing: .openedDrawing
        case let .update(update): .update(update)
        case let .game(kind, need): .game(kind, need)
        case let .together(notice): .together(notice)
        }
    }
}

/// What the partner opened from Together, with what this phone knows of a topic.
nonisolated struct CallTogetherNotice: Equatable, Sendable {
    let together: CallTogether
    /// The topic's name. Nil for a private topic, which is never named outside it, and for a topic
    /// this phone doesn't know.
    var topicTitle: String?
    /// This phone has the topic, so a tap can open it.
    var knowsTopic = false

    /// Where a tap on the callout goes: the same question, topic, round or memory. A topic this phone
    /// doesn't know opens the Topics shelf.
    var link: PaeoniaDeepLink {
        switch together {
        case .question: .dailyToday(coupleDayID: nil)
        case let .topic(key): knowsTopic ? .topic(key: key) : .topics
        case let .round(round): knowsTopic ? .topicRound(round) : .topics
        case let .memory(id): .memory(memoryID: id, showsComments: false)
        }
    }
}

/// What this person has on screen, which decides what the avatar leaves out.
nonisolated struct PresenceViewerPlace: Equatable, Sendable {
    var visibleChat: ThreadChatSubject?
    var openGame: GameKind?
    /// The chat of the game on screen. Nil outside a game.
    var gameChat: GameChatSubject?
    /// The couple's widget drawing is open on the Us tab.
    var isDrawing = false

    /// Where the avatar's Message button goes while no chat waits unread. In a game it opens that
    /// game's chat, whose swipe up is easy to miss, and "Just us" once that chat is open. Elsewhere
    /// it opens "Just us".
    var messageChat: ThreadChatSubject {
        if let gameChat, visibleChat != .game(gameChat) { return .game(gameChat) }
        return .couple
    }
}

/// What the avatar calls out in its capsule. A tap opens the chat, the game or the screen it is about.
nonisolated enum PresenceCallout: Equatable, Sendable {
    case message(PresenceMessageNotice)
    case openedGame(GameKind)
    /// Opens nothing, because the partner is no longer there.
    case leftGame(GameKind)
    case openedDrawing
    case typing(ThreadChatSubject)
    case update(PaeoniaForegroundNotice)
    case game(GameKind, GameNeed)
    case together(CallTogetherNotice)

    var destination: PresenceDestination? {
        switch self {
        case let .message(message): .chat(message.chat)
        case let .openedGame(kind), let .game(kind, _): .game(kind)
        case .openedDrawing: .drawing
        case .leftGame: nil
        case let .typing(chat): .chat(chat)
        case let .update(update): update.deepLink.map(PresenceDestination.link)
        case let .together(notice): .link(notice.link)
        }
    }

    /// Where the partner went stays true until they leave, so it is not missed with a glance away.
    var lasts: Bool {
        switch self {
        case .openedGame, .openedDrawing, .together: true
        case .message, .leftGame, .typing, .update, .game: false
        }
    }

    /// True when it says the partner went to `place`, so a badge for that place would say it twice.
    func names(_ place: PresencePlace) -> Bool {
        switch (self, place) {
        case let (.openedGame(opened), .playing(game)): opened == game
        case (.openedDrawing, .drawing): true
        default: false
        }
    }
}

/// Where the partner is, shown as the avatar's badge.
nonisolated enum PresencePlace: Equatable, Sendable {
    case playing(GameKind)
    case drawing
    case chatting(ThreadChatSubject)
    case here

    /// A game comes before the drawing, and the drawing before a chat.
    init(_ partner: PartnerPresence) {
        if let game = partner.game {
            self = .playing(game)
        } else if partner.isDrawing {
            self = .drawing
        } else if let chat = partner.chat {
            self = .chatting(chat)
        } else {
            self = .here
        }
    }
}

/// What the avatar says about the partner.
nonisolated struct PresencePillStatus: Equatable, Sendable {
    var callout: PresenceCallout?
    var place: PresencePlace

    /// The callout is the notice, or else the chat the partner types in. The chat this person has
    /// on screen makes no typing callout, and a notice that no longer concerns them makes none.
    init(partner: PartnerPresence, notice: PresenceNotice?, viewer: PresenceViewerPlace) {
        place = PresencePlace(partner)
        if let notice, notice.concerns(viewer) {
            callout = notice.callout
        } else {
            callout = partner.typing.flatMap { $0 == viewer.visibleChat ? nil : .typing($0) }
        }
    }
}

/// Where a tap on the partner's avatar goes. `MainTabView` opens it.
nonisolated enum PresenceDestination: Equatable, Sendable {
    /// "Just us" for Message, or the chat a message or typing is about.
    case chat(ThreadChatSubject)
    /// The game the partner is in, for Join and for "Opened".
    case game(GameKind)
    /// The couple's widget drawing, while the partner draws.
    case drawing
    /// Where the partner's notification goes, as if it were tapped.
    case link(PaeoniaDeepLink)
}
