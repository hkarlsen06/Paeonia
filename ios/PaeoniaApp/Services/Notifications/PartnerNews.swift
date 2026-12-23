import Foundation

/// Something the partner did that reaches the open app twice: from a live feed, and from a push, which
/// comes only while this phone allows notifications. `PaeoniaNotificationRouter` tells each one once,
/// whichever comes first.
nonisolated enum PartnerEvent: Hashable, Sendable {
    /// The partner answered the daily question `instanceID`.
    case dailyAnswer(instanceID: UUID)
    case letterArrived(UUID)
    /// The partner opened a letter this person sent.
    case letterOpened(UUID)
    case story(UUID)
    /// A game's turn or ending, by its `GameTurn.id`. No push notice repeats it, because the open app
    /// leaves the game pushes to the live feed.
    case gameTurn(GameKind, id: String)

    /// What a push of `type` tells about. Empty for a push no live feed repeats.
    static func told(byPushOf type: String, _ userInfo: [AnyHashable: Any]) -> Set<PartnerEvent> {
        func id(_ key: String) -> UUID? { (userInfo[key] as? String).flatMap(UUID.init) }
        switch type {
        case "daily_challenge_completed", "partner_answered":
            let ids = (userInfo["instance_ids"] as? [String] ?? []).compactMap(UUID.init)
            return Set(ids.map { .dailyAnswer(instanceID: $0) })
        case "letter_arrived":
            return Set(id("letter_id").map { [.letterArrived($0)] } ?? [])
        case "letter_opened":
            return Set(id("letter_id").map { [.letterOpened($0)] } ?? [])
        case "story_posted":
            return Set(id("story_id").map { [.story($0)] } ?? [])
        case "game_turn_ready", "game_result":
            // A board game's push names the turn as its feed does. The other games' pushes name a round.
            guard let kind = (userInfo["game_kind"] as? String).flatMap(GameKind.init(rawValue:)),
                  let turn = userInfo["round_id"] as? String else { return [] }
            return [.gameTurn(kind, id: turn)]
        default:
            return []
        }
    }
}

/// What the live feeds newly show the partner did, in the words of the push about it, oldest first. Each
/// reads two versions of a feed and tells only what came after `start`, when this person last came to
/// the app, so opening the app never repeats what happened while it was away.
nonisolated enum PartnerNews {
    /// `isSending` says this person's own answer to a question is still on its way.
    static func answers(
        from old: [DailyChallengeQuestion], to new: [DailyChallengeQuestion], since start: Date,
        isSending: (UUID) -> Bool = { _ in false }
    ) -> [PaeoniaForegroundNotice] {
        let known = Set(old.filter(\.hasPartnerAnswer).map(\.id))
        // A topic has its own notice.
        let answered = new.filter { !$0.isTopicQuestion && !known.contains($0.id) }
        return since(start, answered) { $0.partnerAnswer?.answeredAt }.compactMap { question in
            let event = PartnerEvent.dailyAnswer(instanceID: question.id)
            if question.hasOwnAnswer || isSending(question.id) {
                return notice(
                    .notificationsPartnerNewsAnsweredTooTitle, .notificationsPartnerNewsAnsweredTooMessage,
                    .dailyReveal(instanceID: question.id, coupleDayID: question.coupleDayID), event)
            }
            // Without this person's answer, only today's question is waited for.
            guard question.isCurrentDay else { return nil }
            return notice(
                .notificationsPartnerNewsAnsweredTodayTitle, .notificationsPartnerNewsAnsweredTodayMessage,
                .dailyToday(coupleDayID: question.coupleDayID), event)
        }
    }

    /// Letters that wait to be opened. The envelope of an "Open when" letter has no time, so nothing says
    /// whether it is new, and only its push tells about it.
    static func lettersArrived(from old: [Letter], to new: [Letter], since start: Date) -> [PaeoniaForegroundNotice] {
        let known = Set(old.map(\.id))
        return since(start, new.filter { !known.contains($0.id) }, \.deliveredAt).map {
            notice(
                .notificationsPartnerNewsLetterArrivedTitle, .notificationsPartnerNewsLetterArrivedMessage,
                .mail(letterID: $0.id), .letterArrived($0.id))
        }
    }

    /// Letters this person sent that the partner opened.
    static func lettersOpened(from old: [Letter], to new: [Letter], since start: Date) -> [PaeoniaForegroundNotice] {
        let known = Set(old.filter { $0.openedAt != nil }.map(\.id))
        return since(start, new.filter { !known.contains($0.id) }, \.openedAt).map {
            notice(
                .notificationsPartnerNewsLetterOpenedTitle, .notificationsPartnerNewsLetterOpenedMessage,
                .mail(letterID: $0.id), .letterOpened($0.id))
        }
    }

    static func stories(
        from old: [Story], to new: [Story], by partner: UUID?, since start: Date
    ) -> [PaeoniaForegroundNotice] {
        let known = Set(old.map(\.id))
        let shared = new.filter { $0.authorUserID == partner && $0.seenAt == nil && !known.contains($0.id) }
        return since(start, shared, \.createdAt).map {
            notice(
                .notificationsPartnerNewsStoryTitle, .notificationsPartnerNewsStoryMessage,
                .story(storyID: $0.id, showsReplies: false), .story($0.id))
        }
    }

    /// The games that newly need this person. Nothing is news when either reading came before the games
    /// were first read.
    static func games(
        from old: [GameKind: GameWait]?, to new: [GameKind: GameWait]?, since start: Date
    ) -> [(kind: GameKind, wait: GameWait)] {
        guard let old, let new else { return [] }
        let changed = new.filter { $0.value.need != old[$0.key]?.need }.map { (kind: $0.key, wait: $0.value) }
        return since(start, changed, \.wait.turn.startedAt)
    }

    /// The `items` dated from `start` on, oldest first.
    private static func since<Item>(_ start: Date, _ items: [Item], _ date: (Item) -> Date?) -> [Item] {
        items.compactMap { item in date(item).map { (item, $0) } }
            .filter { $0.1 >= start }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    private static func notice(
        _ title: LocalizedStringResource, _ message: LocalizedStringResource, _ link: PaeoniaDeepLink,
        _ event: PartnerEvent
    ) -> PaeoniaForegroundNotice {
        PaeoniaForegroundNotice(
            title: String(localized: title), message: String(localized: message), deepLink: link,
            showsPartnerAvatar: true, isPartnersDoing: true, events: [event])
    }
}
