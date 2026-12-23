import Foundation
import Testing
import UserNotifications
@testable import PaeoniaApp

/// What the live feeds tell the open app the partner did.
struct PartnerNewsTests {
    private let start = Date(timeIntervalSince1970: 1_782_450_000)
    private let me = UUID()
    private let partner = UUID()

    private func question(
        _ id: UUID = UUID(), partnerAt: Date?, own: Bool = false, isToday: Bool = true, topic: String? = nil
    ) -> DailyChallengeQuestion {
        DailyChallengeQuestion(
            id: id, coupleDayID: UUID(), coupleID: UUID(), localDate: "2026-06-26", effectiveLocalDate: "2026-06-26",
            startsAt: start, endsAt: start.addingTimeInterval(86_400), status: .active, questionID: UUID(),
            questionVersionID: UUID(), questionKey: "news_test_question", prompt: "What made you smile?",
            shortPrompt: "A smile", answerKinds: [.text],
            ownAnswer: own ? DailyQuestionAnswerSummary(id: UUID(), answeredAt: start) : nil,
            partnerAnswer: partnerAt.map { DailyQuestionAnswerSummary(id: UUID(), answeredAt: $0) },
            canViewPartnerAnswer: own, ownAnswerDetail: nil, partnerAnswerDetail: nil, isCurrentDay: isToday,
            topicKey: topic)
    }

    private func letter(_ id: UUID, deliveredAt: Date?, openedAt: Date? = nil) -> Letter {
        Letter(
            id: id, authorUserID: partner, recipientUserID: me, templateKey: nil, body: nil, mediaAssetID: nil,
            deliveryKind: nil, deliverAt: nil, state: openedAt == nil ? .delivered : .opened,
            deliveredAt: deliveredAt, openedAt: openedAt, createdAt: nil)
    }

    @Test func thePartnersAnswerIsNewsWithoutAPush() throws {
        let id = UUID()
        let old = [question(id, partnerAt: nil)]
        let new = [question(id, partnerAt: start.addingTimeInterval(9))]

        let news = try #require(PartnerNews.answers(from: old, to: new, since: start).first)
        #expect(news.events == [.dailyAnswer(instanceID: id)])
        #expect(news.deepLink == .dailyToday(coupleDayID: new[0].coupleDayID))
        #expect(news.isPartnersDoing)
        #expect(PartnerNews.answers(from: new, to: new, since: start).isEmpty)
    }

    @Test func anAnswerToWhatThisPersonAnsweredOpensTheReveal() {
        let id = UUID()
        let new = [question(id, partnerAt: start.addingTimeInterval(9), own: true, isToday: false)]
        #expect(PartnerNews.answers(from: [], to: new, since: start).map(\.deepLink)
            == [.dailyReveal(instanceID: id, coupleDayID: new[0].coupleDayID)])

        let sending = [question(id, partnerAt: start.addingTimeInterval(9))]
        #expect(PartnerNews.answers(from: [], to: sending, since: start) { $0 == id }.map(\.deepLink)
            == [.dailyReveal(instanceID: id, coupleDayID: sending[0].coupleDayID)])
    }

    /// The first load of a feed, a relaunch, or a return from the background, where a system alert
    /// already told it. A feed's old version is then empty or from before the app left.
    @Test func whatHappenedBeforeTheAppOpenedIsNotNews() {
        let before = start.addingTimeInterval(-1)
        let id = UUID()
        #expect(PartnerNews.answers(from: [], to: [question(partnerAt: before)], since: start).isEmpty)
        #expect(PartnerNews.lettersArrived(from: [], to: [letter(id, deliveredAt: before)], since: start).isEmpty)
        let opened = letter(id, deliveredAt: before, openedAt: before)
        #expect(PartnerNews.lettersOpened(from: [], to: [opened], since: start).isEmpty)
        #expect(PartnerNews.stories(from: [], to: [story(id, at: before)], by: partner, since: start).isEmpty)
        #expect(PartnerNews.games(from: [:], to: [.ludo: wait("1:4", at: before)], since: start).isEmpty)
        #expect(PartnerNews.games(from: nil, to: [.ludo: wait("1:4", at: start)], since: start).isEmpty)
    }

    @Test func someAnswersAndLettersStayQuiet() {
        let later = start.addingTimeInterval(9)
        // An earlier day this person never answered, and a topic, which has its own notice.
        #expect(PartnerNews.answers(from: [], to: [question(partnerAt: later, isToday: false)], since: start).isEmpty)
        #expect(PartnerNews.answers(
            from: [], to: [question(partnerAt: later, own: true, topic: "flirt")], since: start).isEmpty)
        #expect(PartnerNews.lettersArrived(from: [], to: [letter(UUID(), deliveredAt: nil)], since: start).isEmpty)
        #expect(PartnerNews.stories(from: [], to: [story(UUID(), at: later)], by: me, since: start).isEmpty)
    }

    @Test func twoOfAKindInOneUpdateAreBothNewsOldestFirst() {
        let first = UUID()
        let second = UUID()
        let one = start.addingTimeInterval(1)
        let two = start.addingTimeInterval(2)
        #expect(PartnerNews.answers(
            from: [], to: [question(second, partnerAt: two), question(first, partnerAt: one)], since: start
        ).map(\.events) == [[.dailyAnswer(instanceID: first)], [.dailyAnswer(instanceID: second)]])
        #expect(PartnerNews.lettersArrived(
            from: [], to: [letter(second, deliveredAt: two), letter(first, deliveredAt: one)], since: start
        ).map(\.events) == [[.letterArrived(first)], [.letterArrived(second)]])
        #expect(PartnerNews.stories(
            from: [], to: [story(second, at: two), story(first, at: one)], by: partner, since: start
        ).map(\.events) == [[.story(first)], [.story(second)]])
        #expect(PartnerNews.games(
            from: [:], to: [.ludo: wait("1:4", at: two), .connectFour: wait("1:7", at: one)], since: start
        ).map(\.kind) == [.connectFour, .ludo])
    }

    @Test func aLaterTurnInTheSameGameIsNews() {
        let first = [GameKind.ludo: wait("1:4", at: start)]
        #expect(PartnerNews.games(from: [:], to: first, since: start).map(\.wait.turn.id) == ["1:4"])
        #expect(PartnerNews.games(from: first, to: first, since: start).isEmpty)
        #expect(PartnerNews.games(from: first, to: [:], since: start).isEmpty)
        let later = [GameKind.ludo: wait("1:6", at: start.addingTimeInterval(8))]
        #expect(PartnerNews.games(from: [:], to: later, since: start).map(\.wait.turn.id) == ["1:6"])
    }

    /// A turn in Notification Center and the same turn in the feed are one event.
    @Test func aBoardGamesPushNamesTheTurnItsFeedShows() throws {
        let game = BoardGameDataFixture.game(kind: .ludo, gameNumber: 2, moves: [3, 5, 1])
        let turn = try #require(game.turn(for: BoardGameDataFixture.me))
        let push = PartnerEvent.told(byPushOf: "game_turn_ready", ["game_kind": "ludo", "round_id": "2:3"])
        #expect(push == [.gameTurn(.ludo, id: turn.id)])
        #expect(game.turn(for: BoardGameDataFixture.partner) == nil)
    }

    private func story(_ id: UUID, at date: Date) -> Story {
        Story(id: id, authorUserID: partner, mediaAssetID: UUID(), caption: nil, createdAt: date)
    }

    private func wait(_ turn: String, at date: Date) -> GameWait {
        GameWait(need: .yourTurn, turn: GameTurn(id: turn, startedAt: date))
    }
}

/// One event gives one notice, whichever of the live feed and the push comes first.
@MainActor
final class PartnerNoticeRoutingTests {
    private let router = PaeoniaNotificationRouter(spacing: .milliseconds(1))
    private var told: [String?] = []

    init() {
        router.takePartnerNotices(for: self) { [weak self] notice in
            self?.told.append(notice.title)
            return true
        }
    }

    nonisolated static let id = UUID()
    /// A kind both sides tell, as its push names the event.
    nonisolated struct Kind: Sendable, CustomTestStringConvertible {
        let event: PartnerEvent
        let type: String
        let key: String
        var testDescription: String { type }
    }

    nonisolated static let everyKind = [
        Kind(event: .dailyAnswer(instanceID: id), type: "daily_challenge_completed", key: "instance_ids"),
        Kind(event: .dailyAnswer(instanceID: id), type: "partner_answered", key: "instance_ids"),
        Kind(event: .letterArrived(id), type: "letter_arrived", key: "letter_id"),
        Kind(event: .letterOpened(id), type: "letter_opened", key: "letter_id"),
        Kind(event: .story(id), type: "story_posted", key: "story_id"),
    ]

    private func live(_ events: Set<PartnerEvent>, link: PaeoniaDeepLink? = nil) -> PaeoniaForegroundNotice {
        PaeoniaForegroundNotice(
            title: "live", message: "", deepLink: link, showsPartnerAvatar: true, isPartnersDoing: true, events: events)
    }

    private func push(_ kind: Kind) throws -> PaeoniaForegroundNotice {
        let content = UNMutableNotificationContent()
        content.title = "push"
        let id = Self.id.uuidString.lowercased()
        content.userInfo = [
            "type": kind.type, "actor_user_id": UUID().uuidString, kind.key: kind.key == "instance_ids" ? [id] : id,
        ]
        return try #require(PaeoniaAppDelegate.foregroundNotice(for: content))
    }

    /// Longer than a notice keeps the next one waiting.
    private func aWhile() async throws {
        try await Task.sleep(for: .milliseconds(60))
    }

    @Test(arguments: everyKind)
    func aPushAfterTheLiveNoticeStaysQuiet(kind: Kind) async throws {
        router.presentForegroundNotice(live([kind.event]))
        try await aWhile()
        router.presentForegroundNotice(try push(kind))
        try await aWhile()
        #expect(told == ["live"])
    }

    @Test(arguments: everyKind)
    func theLiveFeedAfterThePushStaysQuiet(kind: Kind) async throws {
        router.presentForegroundNotice(try push(kind))
        try await aWhile()
        router.presentForegroundNotice(live([kind.event]))
        try await aWhile()
        #expect(told == ["push"])
    }

    /// iOS showed the alert before the app opened, and a phone whose clock is slow takes the event for new.
    @Test(arguments: everyKind)
    func whatAnAlertToldInTheBackgroundStaysQuiet(kind: Kind) async throws {
        router.markTold(try push(kind).events)
        router.presentForegroundNotice(live([kind.event]))
        try await aWhile()
        #expect(told.isEmpty)
    }

    @Test func eventsCloseTogetherAreAllTold() async throws {
        for event in [PartnerEvent.dailyAnswer(instanceID: UUID()), .dailyAnswer(instanceID: UUID()), .story(UUID())] {
            router.presentForegroundNotice(live([event]))
        }
        // The first one keeps its place until it has been read.
        #expect(told.count == 1)
        try await aWhile()
        #expect(told.count == 3)
    }

    @Test func aTurnIsToldOnceAndTheNextTurnIsToldToo() async throws {
        var turns: [String] = []
        for turn in ["1:4", "1:4", "1:6"] {
            router.tellOnce([.gameTurn(.ludo, id: turn)]) { turns.append(turn); return true }
            try await aWhile()
        }
        #expect(turns == ["1:4", "1:6"])
    }

    /// The game pushes the open app leaves to the feed, and the ones only a push tells.
    @Test func onlyOneSideTellsAGameTurn() throws {
        func notice(_ type: String, _ game: GameKind) -> PaeoniaForegroundNotice? {
            let content = UNMutableNotificationContent()
            content.title = "push"
            content.userInfo = ["type": type, "game_kind": game.rawValue, "actor_user_id": UUID().uuidString]
            return PaeoniaAppDelegate.foregroundNotice(for: content)
        }
        for type in ["game_turn_ready", "game_result"] {
            for game in GameKind.allCases { #expect((notice(type, game) != nil) == (game == .piccante)) }
        }
        #expect(notice("game_turn_reminder", .piccante) == nil)
    }

    @Test func aNoticeThatWaitedAsTheAppLeftIsLeftToItsPush() async throws {
        let first = PartnerEvent.story(UUID())
        let second = PartnerEvent.story(UUID())
        router.presentForegroundNotice(live([first]))
        router.presentForegroundNotice(live([second]))
        router.dropWaitingNotices()
        try await aWhile()
        #expect(told.count == 1)
        router.presentForegroundNotice(live([first]))
        router.presentForegroundNotice(live([second]))
        try await aWhile()
        #expect(told.count == 2)
    }

    @Test func whatTheScreenShowedIsNotToldLater() async throws {
        let event = PartnerEvent.dailyAnswer(instanceID: UUID())
        router.screen = .questions
        router.questionsInView = [.today]
        router.presentForegroundNotice(live([event], link: .dailyToday(coupleDayID: nil)))
        router.screen = .elsewhere
        router.presentForegroundNotice(live([event], link: .dailyToday(coupleDayID: nil)))
        try await aWhile()
        #expect(told.isEmpty)
    }

    @Test func theQuestionsTabHoldsBackOnlyWhatIsScrolledIntoView() async throws {
        router.screen = .questions
        router.presentForegroundNotice(live([], link: .dailyToday(coupleDayID: nil)))
        try await aWhile()
        router.questionsInView = [.topics]
        router.presentForegroundNotice(live([], link: .dailyToday(coupleDayID: nil)))
        try await aWhile()
        #expect(told.count == 2)
        router.presentForegroundNotice(live([], link: .topics))
        try await aWhile()
        #expect(told.count == 2)
    }
}
