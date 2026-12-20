import Foundation

nonisolated enum PaeoniaDeepLink: Equatable, Sendable, Hashable {
    case widgetDrawing
    /// `paeonia://widget/photo`: the photo on each partner's widget. Opens the photo screen over the Us tab.
    case widgetPhoto
    case dailyReveal(instanceID: UUID, coupleDayID: UUID?)
    /// A question's chat. A couple has one chat per question.
    case dailyChat(questionID: UUID)
    case gameChat(kind: GameKind)
    /// `paeonia://chat`: the couple chat ("Just us"), the one chat that is not about anything
    /// in particular. A message push in it opens it.
    case coupleChat
    /// Message on the partner's drawing at the end of the first day sequence. Opens Us, and
    /// then "Just us" over it the way the Us tab's button does. No URL opens it.
    case firstDayChat
    case dailyToday(coupleDayID: UUID?)
    /// "Answer now" at the end of the first day sequence. Opens today's question in place of
    /// the sequence, and closing it lands on Home with the things to try. No URL opens it.
    case firstDayAnswer
    /// `paeonia://topics`: the partner answered topic questions. Opens the Topics shelf.
    case topics
    /// One topic, by its key, which the partner opened during a call. No URL opens it.
    case topic(key: String)
    /// The topics a live round can use, from Together during a call. No URL opens it.
    case topicRoundPicker
    /// A live round of a topic on one question, which the partner started during a call. It opens
    /// over the screen in front. No URL opens it.
    case topicRound(TopicRound)
    case memories
    /// `paeonia://memories/memory?memoryId=...`: opens one memory. `showsComments` (`&comments=1`)
    /// is for a comment push, so the memory opens on its comments.
    case memory(memoryID: UUID, showsComments: Bool)
    /// Siri's "open this photo": one memory, on one of its photos. No URL opens it.
    case memoryPhoto(memoryID: UUID, mediaAssetID: UUID)
    /// Siri brought photos from another app for a new memory. Opens the new-memory form with
    /// them. They wait in `MemoryPhotoInbox` until then. No URL opens it.
    case newMemory(photoIDs: [UUID])
    /// Siri's in-app search: opens Search with `term` typed in. No URL opens it.
    case search(term: String)
    /// `paeonia://stories`: opens Home, where the ring shows the stories.
    case stories
    /// `paeonia://stories/story?storyId=...`: opens one story in the viewer. `showsReplies`
    /// (`&replies=1`) is for a reply push, so the story opens with its replies.
    case story(storyID: UUID, showsReplies: Bool)
    /// `paeonia://mail/<letter id>`: opens Mail on that letter, and `paeonia://mail` on the
    /// mailbox. Mirrors `letterDeepLink` in `backend/convex/lib/deepLinks.ts`.
    case mail(letterID: UUID?)
    /// `paeonia://us`: opens the Us tab, for example after the partner joined.
    case us
    /// `paeonia://recap/<yyyy-MM-dd>`: the anniversary push. Opens that recap over the Us tab.
    /// Mirrors `recapDeepLink` in `backend/convex/lib/deepLinks.ts`.
    case recap(anniversaryDate: String)
    /// `paeonia://dates`: a reminder about a birthday, the anniversary or a countdown.
    /// Opens Home with the dates timeline on top.
    case dates
    /// `paeonia://games/<path>`, for every `GameKind`.
    case game(GameKind)
    /// `paeonia://games`: the Games tab's hub, as a game from Together on a call opens it.
    case gamesHub
    /// `paeonia://call` or `paeonia://call?video=1`: opens the full call screen ready to call,
    /// without starting, answering, rejoining or turning a camera on.
    case call(video: Bool)
    case streak
    case subscription
    /// `paeonia://settings/data-export`: the download of the person's data is ready. Opens its screen.
    case dataExport
    /// `paeonia://settings/problem-reports`: the developer replied to a problem report. Opens Report a
    /// problem in the You tab. Mirrors `problemReportsDeepLink` in `backend/convex/lib/deepLinks.ts`.
    case problemReports

    static let scheme = "paeonia"

    static var appStoreSubscriptionsURL: URL {
        guard let url = URL(string: "https://apps.apple.com/account/subscriptions") else {
            preconditionFailure("Invalid App Store subscriptions URL")
        }
        return url
    }

    init?(_ url: URL) {
        if let widgetDeepLink = PaeoniaWidgetDeepLink(url) {
            switch widgetDeepLink {
            case .drawing:
                self = .widgetDrawing
            case .photo:
                self = .widgetPhoto
            }
            return
        }

        guard url.scheme?.lowercased() == Self.scheme,
              let host = url.host()?.lowercased()
        else {
            return nil
        }

        let pathComponents = url.pathComponents.filter { $0 != "/" }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        guard let link = Self.link(host: host, pathComponents: pathComponents, query: query) else {
            return nil
        }
        self = link
    }

    /// Links that are just a host, such as `paeonia://memories`.
    private static let hostOnlyLinks: [String: Self] = [
        "topics": .topics,
        "games": .gamesHub,
        "memories": .memories,
        "stories": .stories,
        "us": .us,
        "dates": .dates,
        "chat": .coupleChat,
        "streak": .streak,
        "mail": .mail(letterID: nil),
    ]

    private static func link(host: String, pathComponents: [String], query: [URLQueryItem]) -> Self? {
        switch (host, pathComponents) {
        case ("daily", _):
            dailyLink(pathComponents: pathComponents, query: query)
        case ("games", _) where pathComponents.count == 1:
            GameKind(path: pathComponents[0]).map(Self.game)
        case ("memories", ["memory"]):
            query.uuidValue(named: "memoryId").map {
                .memory(memoryID: $0, showsComments: query.flag(named: "comments"))
            }
        case ("mail", _) where pathComponents.count == 1:
            UUID(uuidString: pathComponents[0]).map { .mail(letterID: $0) }
        case ("stories", ["story"]):
            query.uuidValue(named: "storyId").map {
                .story(storyID: $0, showsReplies: query.flag(named: "replies"))
            }
        case ("settings", _):
            settingsLinks[pathComponents.joined(separator: "/")]
        case (_, []):
            hostLink(host: host, query: query)
        default:
            recapLink(host: host, pathComponents: pathComponents)
        }
    }

    private static func hostLink(host: String, query: [URLQueryItem]) -> Self? {
        if host == "call" {
            return .call(video: query.flag(named: "video"))
        }
        return hostOnlyLinks[host]
    }

    /// Links under `paeonia://settings/`.
    private static let settingsLinks: [String: Self] = [
        "subscription": .subscription,
        "data-export": .dataExport,
        "problem-reports": .problemReports,
    ]

    private static func recapLink(host: String, pathComponents: [String]) -> Self? {
        guard host == "recap", pathComponents.count == 1,
              pathComponents[0].wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil
        else { return nil }
        return .recap(anniversaryDate: pathComponents[0])
    }

    private static func dailyLink(pathComponents: [String], query: [URLQueryItem]) -> Self? {
        switch pathComponents {
        case ["reveal"]:
            query.uuidValue(named: "instanceId").map {
                .dailyReveal(instanceID: $0, coupleDayID: query.uuidValue(named: "coupleDayId"))
            }
        case ["today"]:
            .dailyToday(coupleDayID: query.uuidValue(named: "coupleDayId"))
        case ["game-chat"]:
            query.first(where: { $0.name == "kind" })?.value.flatMap(GameKind.init(rawValue:)).map {
                .gameChat(kind: $0)
            }
        case ["chat"]:
            query.uuidValue(named: "questionId").map { .dailyChat(questionID: $0) }
        default:
            nil
        }
    }

    /// Every backend push carries a `deeplink` URL. The notification service
    /// extension keeps it when it rewrites a widget alert.
    init?(notificationUserInfo userInfo: [AnyHashable: Any]) {
        guard let deeplink = userInfo["deeplink"] as? String,
              let url = URL(string: deeplink.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            return nil
        }
        self.init(url)
    }
}

private extension Array where Element == URLQueryItem {
    nonisolated func uuidValue(named name: String) -> UUID? {
        guard let value = first(where: { $0.name == name })?.value else {
            return nil
        }
        return UUID(uuidString: value)
    }

    /// True for `name=1`.
    nonisolated func flag(named name: String) -> Bool {
        first(where: { $0.name == name })?.value == "1"
    }
}
