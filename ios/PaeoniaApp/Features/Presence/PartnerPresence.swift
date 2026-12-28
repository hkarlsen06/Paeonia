import SwiftUI

/// Where a person is in Paeonia, as their phone tells the partner's phone over the relay
/// (`PresenceRelayMessage`). The partner can join them from the avatar's status card.
/// A screen the partner could not follow into, or one that would give a surprise away, such as a
/// letter being written, counts as its tab. A new place also joins `MainTabView.presencePlace`.
nonisolated enum AppPlace: Codable, Hashable, Sendable {
    case tab(TabPlace)
    case game(GameKind)
    /// The couple's widget drawing.
    case drawing
    case chat(ThreadChatSubject)
    /// A topic's screen, by key.
    case topic(String)
    case memory(UUID)
    /// A live topic round on screen. It covers every tab and chat, so it comes before them.
    case round(TopicRound)
    /// Today's question, in its answer flow. An earlier question's flow counts as its tab.
    case todaysQuestion
    /// The full call screen.
    case call

    /// A small symbol in the online dot. Browsing tabs stays quiet.
    var activitySymbol: String? {
        switch self {
        case .tab, .call: nil
        case .game: "gamecontroller.fill"
        case .drawing: "pencil"
        case .chat: "bubble.left.fill"
        case .memory: "photo.fill"
        case .topic, .round, .todaysQuestion: "questionmark"
        }
    }

    /// The game open here, with or without its chat over the board.
    var game: GameKind? {
        switch self {
        case let .game(kind): kind
        case let .chat(.game(chat)): chat.kind
        default: nil
        }
    }
}

/// A tab as a place, or the You page, which was a tab of its own up to 1.1. Those versions only
/// read the names they know, so You keeps its old one.
nonisolated enum TabPlace: String, Codable, Sendable {
    case us, questions, games, memories
    case you = "settings"

    /// Nil for the camera. Versions up to 1.1 can't read it, and a picture being made for the
    /// partner stays a surprise.
    init?(_ tab: MainTab) {
        switch tab {
        case .camera: return nil
        case .us: self = .us
        case .questions: self = .questions
        case .games: self = .games
        case .memories: self = .memories
        }
    }

    /// Nil for You, a page on Us.
    var mainTab: MainTab? {
        MainTab(rawValue: rawValue)
    }

    var title: LocalizedStringResource {
        mainTab?.title ?? .mainTabSettings
    }

    var systemImage: String {
        mainTab?.systemImage ?? "person.crop.circle.fill"
    }
}

/// The partner while they have Paeonia open.
nonisolated struct PartnerPresence: Equatable, Sendable {
    /// Nil while only the server's rooms say they are here, and none of them names a place.
    var place: AppPlace?
    /// The memory photo the partner has on screen.
    var memoryPhoto: MemoryPhotoPlace?
    /// The chat the partner types in.
    var typing: ThreadChatSubject?
}

/// What this phone knows of the partner.
nonisolated enum PartnerState: Equatable, Sendable {
    /// Either of the two hides their presence ("Show when I'm here"), so neither sees the other.
    case hidden
    /// Out of the app. `since` is when they left, when anyone knows.
    case away(since: Date?)
    case here(PartnerPresence)

    var presence: PartnerPresence? {
        if case let .here(presence) = self { presence } else { nil }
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

/// One reading of the presence query: each partner's "Show when I'm here", and the partner's rooms
/// on the server while they are in the app and both show it.
nonisolated struct PartnerPresenceReading: Equatable, Sendable {
    var showsPresence: Bool
    var partnerShowsPresence: Bool
    var partner: PartnerPresence?

    var bothShow: Bool { showsPresence && partnerShowsPresence }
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
    /// The ring pill or the call's bubble. The partner's messages and notifications keep their
    /// banners around them.
    case small
    /// The full call screen, which hides the banners, so it says the partner's messages and
    /// notifications as well.
    case fullScreen
}

/// Something the partner just did that the avatar says for a moment.
nonisolated enum PresenceNotice: Equatable, Sendable {
    case message(PresenceMessageNotice)
    /// The partner left Paeonia. Their face turns gray as it shows.
    case leftApp
    /// A notification from the partner that arrived while the app is open, such as a letter or a
    /// story.
    case update(PaeoniaForegroundNotice)
    /// A game newly needs this person.
    case game(GameKind, GameNeed)
    /// The partner turned location sharing on.
    case startedSharingLocation
    /// The partner sees when this person is here too, said once per phone (`PartnerSeesYouLine`).
    case partnerSeesYou

    /// True when the notice tells this person something new. A message must come from a chat they
    /// don't have on screen, and a game that needs them must not be the one they have open, unless
    /// the full call screen covers it.
    func concerns(_ viewer: PresenceViewerPlace, isUnderCall: Bool = false) -> Bool {
        switch self {
        case let .message(message): message.chat != viewer.visibleChat
        case let .game(kind, _): isUnderCall || viewer.place.game != kind
        case .leftApp, .update, .startedSharingLocation, .partnerSeesYou: true
        }
    }

    /// False once the partner is back, for a notice that says they left.
    func isTrue(of partner: PartnerState?) -> Bool {
        if case .leftApp = self, case .here = partner { false } else { true }
    }

    /// False for a game that needs this person, which is the game's news, so it stays when the partner
    /// leaves or hides their presence.
    var isAboutPartner: Bool {
        if case .game = self { false } else { true }
    }

    /// On a call, a game that needs this person shows only on the full call screen, so it goes when
    /// the call shrinks. Beside a small call a banner says it.
    var isFullScreenOnly: Bool {
        if case .game = self { true } else { false }
    }

    var callout: PresenceCallout {
        switch self {
        case let .message(message): .message(message)
        case .leftApp: .leftApp
        case let .update(update): .update(update)
        case let .game(kind, need): .game(kind, need)
        case .startedSharingLocation: .startedSharingLocation
        case .partnerSeesYou: .partnerSeesYou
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
        case .drawing: .widgetDrawing
        case .games: .gamesHub
        }
    }

    /// This person is already where the partner went, however they got there, so it is done: today's
    /// question, the same topic, memory or round's topic, the drawing, or Games or a game.
    func isDone(at place: AppPlace) -> Bool {
        switch (together, place) {
        case (.question, .todaysQuestion), (.drawing, .drawing), (.games, .tab(.games)), (.games, .game): true
        case let (.topic(key), .topic(here)): key == here
        case let (.memory(id), .memory(here)): id == here
        case let (.round(invited), .round(here)): invited.topicKey == here.topicKey
        default: false
        }
    }
}

/// What this person has on screen, which decides what the avatar leaves out.
nonisolated struct PresenceViewerPlace: Equatable, Sendable {
    /// Where this person is, as their phone tells the partner. The partner's pill hides while it is
    /// the same place.
    var place = AppPlace.tab(.us)
    var visibleChat: ThreadChatSubject?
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
    /// Opens nothing, because the partner is no longer here.
    case leftApp
    case typing(ThreadChatSubject)
    case update(PaeoniaForegroundNotice)
    case game(GameKind, GameNeed)
    /// Opens the Us tab, where the map shows the partner.
    case startedSharingLocation
    /// Opens "Show when I'm here".
    case partnerSeesYou
    /// What the partner opened from Together. It stays on the call until it is dealt with
    /// (`PartnerPresenceModel.callTogether`), and never shows in the avatar.
    case together(CallTogetherNotice)

    var destination: PresenceDestination? {
        switch self {
        case let .message(message): .place(.chat(message.chat))
        case let .game(kind, _): .place(.game(kind))
        case .leftApp: nil
        case let .typing(chat): .place(.chat(chat))
        case let .update(update): update.deepLink.map(PresenceDestination.link)
        case let .together(notice): .link(notice.link)
        case .startedSharingLocation: .link(.us)
        case .partnerSeesYou: .presenceSetting
        }
    }
}

/// What the avatar says about the partner.
nonisolated struct PresencePillStatus: Equatable, Sendable {
    var callout: PresenceCallout?
    /// Nil while the partner is away.
    var presence: PartnerPresence?
    /// When the partner left, while they are away.
    var awaySince: Date?
    /// The status card and VoiceOver keep this destination after the label fades.
    var joinablePlace: AppPlace?
    /// The temporary shortcut beside the avatar.
    var showsActivityPill = false
    var pill: AppPlace? { showsActivityPill ? joinablePlace : nil }
    /// The partner just got to where this person is, so the pill says "Here with you" for a moment.
    var hasJustMet = false

    var isAway: Bool { presence == nil }

    /// The callout is the notice, or else the chat the partner types in. The chat this person has
    /// on screen makes no typing callout, and a notice that no longer concerns them makes none.
    init?(partner: PartnerState?, notice: PresenceNotice?, viewer: PresenceViewerPlace) {
        switch partner {
        case let .here(presence):
            self.presence = presence
            joinablePlace = presence.place.flatMap { $0 == viewer.place ? nil : $0 }
            callout = presence.typing.flatMap { $0 == viewer.visibleChat ? nil : .typing($0) }
        case let .away(since):
            awaySince = since
        case .hidden, nil:
            return nil
        }
        if let notice, notice.concerns(viewer) { callout = notice.callout }
    }
}

/// Where a tap on the partner's avatar goes. `MainTabView` opens it.
nonisolated enum PresenceDestination: Equatable, Sendable {
    /// A place in the app: the partner's place from the pill, the chat Message or a message opens,
    /// or the game a callout is about.
    case place(AppPlace)
    /// Where the partner's notification goes, as if it were tapped.
    case link(PaeoniaDeepLink)
    /// The sheet about what the partner has right now (`PartnerStatusSheet`).
    case partnerStatus
    /// "Show when I'm here" in the You tab.
    case presenceSetting
}
