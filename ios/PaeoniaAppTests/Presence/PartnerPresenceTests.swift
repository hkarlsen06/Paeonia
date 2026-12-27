import Foundation
import SwiftUI
import Testing
@testable import PaeoniaApp

/// The presence room as this phone sees it.
struct PresenceRelayRoomTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func here(_ place: AppPlace, from socket: String = "robin") -> PresenceRelayEvent {
        .partner(PresenceRelayMessage.Body(from: socket, here: true, place: place))
    }

    /// Versions up to 1.1 drop a whole message whose tab they don't know, and called You `settings`.
    @Test func theYouPageKeepsTheNameOlderVersionsRead() throws {
        let sent = try JSONEncoder().encode(AppPlace.tab(.you))
        #expect(String(bytes: sent, encoding: .utf8) == #"{"tab":{"_0":"settings"}}"#)
    }

    @Test func aSessionThatEndsKeepsThePartnerUntilTheirPhoneComesBack() {
        var room = PresenceRelayRoom()
        room.apply(.connected(socketID: "me", partnerSockets: 1), now: start)
        room.apply(here(.drawing), now: start)
        room.apply(.partnerLeft(socketID: "robin", reason: .expired), now: start)
        #expect(room.partner == .here(.drawing))

        room.apply(.partnerJoined(socketID: "robin-2"), now: start.addingTimeInterval(1))
        room.apply(here(.drawing, from: "robin-2"), now: start.addingTimeInterval(1))
        room.expire(now: start.addingTimeInterval(10))
        #expect(room.partner == .here(.drawing))
    }

    @Test func aSessionThatEndsForGoodLeavesThePartnerAwayAfterTheGrace() {
        var room = PresenceRelayRoom()
        room.apply(.connected(socketID: "me", partnerSockets: 0), now: start)
        room.apply(.partnerJoined(socketID: "robin"), now: start)
        room.apply(here(.tab(.games)), now: start)
        room.apply(.partnerLeft(socketID: "robin", reason: .revoked), now: start)
        #expect(room.nextDeadline == start.addingTimeInterval(PresenceRelayRoom.rejoinGrace))

        room.expire(now: start.addingTimeInterval(PresenceRelayRoom.rejoinGrace))
        #expect(room.partner == .away)
        room.expire(now: start.addingTimeInterval(PresenceRelayRoom.rejoinGrace + PresenceRelayRoom.departureHold))
        #expect(room.partner == nil)
    }

    @Test func partnerSocketsThatHaveNotReportedLeaveItToTheServer() {
        var room = PresenceRelayRoom()
        #expect(room.partner == nil)
        room.apply(.connected(socketID: "me", partnerSockets: 1), now: start)
        #expect(room.partner == nil)

        room.expire(now: start.addingTimeInterval(PresenceRelayRoom.reportWait))
        #expect(room.partner == nil)
    }

    /// A partner whose phone could not reach the relay is still in the app as far as the server knows.
    @Test func aPartnerWithNoSocketIsLeftToTheServer() {
        var room = PresenceRelayRoom()
        room.apply(.connected(socketID: "me", partnerSockets: 0), now: start)
        #expect(room.partner == nil)
    }

    @Test func thePartnersLastSocketLeavingCountsAsAwayUntilTheServerHasNoticed() {
        var room = PresenceRelayRoom()
        room.apply(.connected(socketID: "me", partnerSockets: 0), now: start)
        room.apply(.partnerJoined(socketID: "robin"), now: start)
        room.apply(.partnerLeft(socketID: "robin", reason: .closed), now: start)
        #expect(room.partner == .away)
        #expect(room.nextDeadline == start.addingTimeInterval(PresenceRelayRoom.departureHold))

        room.expire(now: start.addingTimeInterval(PresenceRelayRoom.departureHold))
        #expect(room.partner == nil)
    }

    @Test func aPhoneInTheBackgroundDuringACallIsAway() {
        var room = PresenceRelayRoom()
        room.apply(.connected(socketID: "me", partnerSockets: 0), now: start)
        room.apply(.partner(PresenceRelayMessage.Body(from: "robin", here: false, place: nil)), now: start)
        #expect(room.partner == .away)
    }
}

/// The model takes the relay's word while it is connected, the server's otherwise, and keeps what it
/// knew when neither can say.
@MainActor
struct PartnerPresenceModelTests {
    private let both = PartnerPresenceReading(showsPresence: true, partnerShowsPresence: true, partner: nil)

    private func reading(_ partner: PartnerPresence?) -> PartnerPresenceReading {
        PartnerPresenceReading(showsPresence: true, partnerShowsPresence: true, partner: partner)
    }

    @Test func theRelaySaysWhenThePartnerLeavesBeforeTheServerDoes() async throws {
        let harness = PresenceHarness()
        let task = harness.start()
        defer { task.cancel() }
        harness.readings.yield(reading(PartnerPresence(place: .game(.ludo))))
        harness.link.continuation.yield(.connected(socketID: "me", partnerSockets: 1))
        harness.link.continuation.yield(.partner(.init(from: "robin", here: true, place: .game(.ludo))))
        try await harness.until { harness.model.partner?.presence?.place == .game(.ludo) }

        harness.link.continuation.yield(.partnerLeft(socketID: "robin", reason: .closed))
        try await harness.until { if case .away = harness.model.partner { true } else { false } }
        #expect(harness.model.mode.shownNotice == .leftApp)
        #expect(harness.model.status?.isAway == true)
    }

    @Test func theFirstReadingFindsAPartnerWhoLeftWithoutSayingSo() async throws {
        let harness = PresenceHarness()
        let task = harness.start()
        defer { task.cancel() }
        harness.readings.yield(both)
        try await harness.until { harness.model.partner != nil }
        #expect(harness.model.partner == .away(since: nil))
        #expect(harness.model.mode.shownNotice == nil)
    }

    /// The partner's phone may not reach the relay. The server still has them in the app.
    @Test func aPartnerWithNoRelaySocketIsHereWhileTheServerSaysSo() async throws {
        let harness = PresenceHarness()
        let task = harness.start()
        defer { task.cancel() }
        harness.link.continuation.yield(.connected(socketID: "me", partnerSockets: 0))
        harness.readings.yield(reading(PartnerPresence(place: .tab(.us))))
        try await harness.until { harness.model.partner?.presence?.place == .tab(.us) }
    }

    /// SwiftUI may start the next run before the last one finishes.
    @Test func aRunThatEndsLateLeavesTheNextRunsSocketOpen() async throws {
        let harness = PresenceHarness()
        let first = harness.start()
        try await harness.until { harness.gateway.openedLinks == 1 }
        let second = harness.start()
        defer { second.cancel() }
        try await harness.until { harness.gateway.openedLinks == 2 }
        first.cancel()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!harness.gateway.links[1].isClosed)
    }

    @Test func aDroppedConnectionKeepsThePartnerWhereTheyWere() async throws {
        let harness = PresenceHarness()
        let task = harness.start()
        defer { task.cancel() }
        harness.readings.yield(reading(PartnerPresence(place: .drawing)))
        try await harness.until { harness.model.partner?.presence?.place == .drawing }

        harness.readings.yield(nil)
        harness.link.continuation.yield(.disconnected)
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.model.partner?.presence?.place == .drawing)
        #expect(harness.model.mode.shownNotice == nil)
    }

    @Test func eitherHidingTheirPresenceHidesTheAvatar() async throws {
        let harness = PresenceHarness()
        let task = harness.start()
        defer { task.cancel() }
        harness.link.continuation.yield(.connected(socketID: "me", partnerSockets: 0))
        harness.link.continuation.yield(.partner(.init(from: "robin", here: true, place: .tab(.us))))
        harness.readings.yield(PartnerPresenceReading(showsPresence: true, partnerShowsPresence: false, partner: nil))
        try await harness.until { harness.model.partner == .hidden }
        #expect(!harness.model.isShown)
        #expect(harness.model.partnerHidesPresence)
    }

    @Test func theLaunchAvatarRespectsTheLastSharingChoiceWithoutInventingPresence() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let visibility = PresenceAvatarVisibility(defaults: defaults)
        let couple = UUID()
        let first = PresenceHarness(avatarVisibility: visibility)
        let task = first.start(coupleID: couple)
        defer { task.cancel() }
        try await first.until { first.model.reservesAvatarSpace }
        #expect(first.model.partner == nil)
        #expect(first.model.status == nil)
        first.readings.yield(PartnerPresenceReading(showsPresence: true, partnerShowsPresence: false, partner: nil))
        try await first.until { first.model.partner == .hidden }
        task.cancel()
        await task.value

        let next = PresenceHarness(avatarVisibility: PresenceAvatarVisibility(defaults: defaults))
        let restart = next.start(coupleID: couple)
        defer { restart.cancel() }
        try await next.until { next.gateway.openedLinks == 1 }
        #expect(!next.model.reservesAvatarSpace)
        #expect(!visibility.isHidden(for: UUID()))
        next.readings.yield(both)
        try await next.until { next.model.isShown }
        #expect(!visibility.isHidden(for: couple))
    }

    @Test func anExistingActivityStaysJoinableWithoutReplayingThePill() async throws {
        let harness = PresenceHarness()
        let task = harness.start()
        defer { task.cancel() }
        harness.readings.yield(reading(PartnerPresence(place: .game(.connectFour))))
        try await harness.until { harness.model.status?.joinablePlace == .game(.connectFour) }
        #expect(harness.model.status?.pill == nil)

        harness.model.viewer.place = .game(.connectFour)
        #expect(harness.model.status?.joinablePlace == nil)
        harness.model.viewer.place = .tab(.games)
        #expect(harness.model.status?.joinablePlace == .game(.connectFour))
        #expect(harness.model.status?.pill == nil)
    }

    /// The pill says "Here with you" a moment as the partner arrives, but not for a partner who
    /// was already there when the app opened.
    @Test func meetingThePartnerSaysHereWithYouForAMoment() async throws {
        let harness = PresenceHarness(metDuration: .milliseconds(100))
        let task = harness.start()
        defer { task.cancel() }
        harness.readings.yield(reading(PartnerPresence(place: .tab(.us))))
        try await harness.until { harness.model.partner?.presence?.place == .tab(.us) }
        #expect(harness.model.status?.hasJustMet == false)

        harness.readings.yield(reading(PartnerPresence(place: .tab(.games))))
        try await harness.until { harness.model.status?.joinablePlace == .tab(.games) }
        #expect(harness.model.status?.pill == nil)
        harness.readings.yield(reading(PartnerPresence(place: .tab(.us))))
        try await harness.until { harness.model.status?.hasJustMet == true }
        try await harness.until { harness.model.status?.hasJustMet == false }
        #expect(harness.model.status?.pill == nil)
    }

    /// Partners often leave right after their move, and the turn is the news.
    @Test func aGameThatNeedsThisPersonShowsInTheAvatarUntilTheyOpenIt() async throws {
        let harness = PresenceHarness()
        let task = harness.start()
        defer { task.cancel() }
        harness.model.viewer.place = .tab(.games)
        harness.readings.yield(reading(PartnerPresence(place: .game(.connectFour))))
        try await harness.until { harness.model.partner?.presence != nil }

        #expect(harness.model.gameNeedsYou(.connectFour, .yourTurn))
        #expect(harness.model.status?.callout == .game(.connectFour, .yourTurn))
        harness.readings.yield(both)
        try await harness.until { harness.model.status?.isAway == true }
        #expect(harness.model.status?.callout == .game(.connectFour, .yourTurn))

        harness.model.viewer.place = .game(.connectFour)
        #expect(harness.model.mode.shownNotice == nil)
        #expect(harness.model.gameNeedsYou(.connectFour, .yourTurn))
        #expect(harness.model.mode.shownNotice == nil)
    }

    /// The caller then shows a banner.
    @Test func aGameThatNeedsThisPersonIsLeftToABannerWhenTheAvatarCannotSayIt() async throws {
        let harness = PresenceHarness()
        #expect(!harness.model.gameNeedsYou(.ludo, .yourTurn))
        let task = harness.start()
        defer { task.cancel() }
        harness.readings.yield(PartnerPresenceReading(showsPresence: true, partnerShowsPresence: false, partner: nil))
        try await harness.until { harness.model.partner == .hidden }
        #expect(!harness.model.gameNeedsYou(.ludo, .yourTurn))

        harness.readings.yield(both)
        try await harness.until { harness.model.isShown }
        harness.model.callCover = .small
        #expect(!harness.model.gameNeedsYou(.ludo, .yourTurn))
        harness.model.callCover = .fullScreen
        harness.model.viewer.place = .game(.ludo)
        #expect(harness.model.gameNeedsYou(.ludo, .yourTurn))
        #expect(harness.model.callCallout == .game(.ludo, .yourTurn))
    }

    /// At the edge, or on a screen without room for it, the avatar is only a tab.
    @Test func newsIsLeftToABannerWhileTheAvatarIsOnlyATab() async throws {
        let harness = PresenceHarness()
        let task = harness.start()
        defer { task.cancel() }
        harness.readings.yield(both)
        try await harness.until { harness.model.isShown }
        let message = PresenceNotice.message(PresenceMessageNotice(messageID: UUID(), chat: .couple, preview: "Hi"))
        let update = PresenceNotice.update(PaeoniaForegroundNotice(
            title: "Robin answered too", message: "", deepLink: nil, showsPartnerAvatar: true, isPartnersDoing: true))

        harness.model.hasRoomForAvatar = false
        for notice in [message, update, .startedSharingLocation] { #expect(!harness.model.receive(notice)) }
        #expect(!harness.model.receiveNow(update))
        #expect(!harness.model.gameNeedsYou(.ludo, .yourTurn))

        harness.model.hasRoomForAvatar = true
        harness.model.tuck(.trailing)
        #expect(!harness.model.receive(message))
        harness.model.untuck()
        #expect(harness.model.mode.shownNotice == nil)
        #expect(harness.model.receive(message))
        #expect(harness.model.mode.shownNotice == message)

        harness.model.clearNotice()
        harness.model.expandStatusCard()
        #expect(harness.model.receive(message))
        harness.model.collapse()
        #expect(harness.model.mode.shownNotice == message)
    }

    @Test func aWithdrawnMessageCannotReturnWhenTheStatusCardCloses() async throws {
        let harness = PresenceHarness()
        let task = harness.start()
        defer { task.cancel() }
        harness.readings.yield(both)
        let model = harness.model
        try await harness.until { model.isShown }
        let notice = PresenceNotice.message(.init(messageID: UUID(), chat: .couple, preview: "Hi"))
        model.expandStatusCard()
        #expect(model.receive(notice))
        model.dismissChatNotices { $0 == .couple }
        model.collapse()
        #expect(model.mode.shownNotice == nil)

        model.callCover = .fullScreen
        #expect(model.receive(notice))
        model.dismissChatNotices { $0 != .couple }
        #expect(model.callNotice == notice)
        model.dismissChatNotices { $0 == .couple }
        #expect(model.callNotice == nil)
    }

    /// Partners often answer and leave at once.
    @Test func aPartnerWhoLeavesDoesNotTakeTheirNewsAway() async throws {
        let harness = PresenceHarness()
        let task = harness.start()
        defer { task.cancel() }
        harness.readings.yield(reading(PartnerPresence(place: .todaysQuestion)))
        try await harness.until { harness.model.partner?.presence != nil }
        let answer = PresenceNotice.update(PaeoniaForegroundNotice(
            title: "Robin answered too", message: "", deepLink: nil, showsPartnerAvatar: true, isPartnersDoing: true))

        #expect(harness.model.receiveNow(answer))
        harness.readings.yield(both)
        try await harness.until { harness.model.status?.isAway == true }
        #expect(harness.model.mode.shownNotice == answer)
    }

    @Test func aTurnPlayedElsewhereTakesItsNoticeAway() async throws {
        let harness = PresenceHarness()
        let task = harness.start()
        defer { task.cancel() }
        harness.readings.yield(both)
        try await harness.until { harness.model.isShown }
        #expect(harness.model.gameNeedsYou(.ludo, .yourTurn))
        harness.model.dropGameNotice(unlessIn: [.ludo: .yourTurn, .mindMeld: .yourTurn])
        #expect(harness.model.mode.shownNotice == .game(.ludo, .yourTurn))
        harness.model.dropGameNotice(unlessIn: [.mindMeld: .yourTurn])
        #expect(harness.model.mode.shownNotice == nil)
    }

    @Test func thisPhoneTellsThePartnerWhereItIs() async throws {
        let harness = PresenceHarness()
        let task = harness.start()
        defer { task.cancel() }
        harness.model.viewer.place = .chat(.couple)
        harness.readings.yield(both)
        harness.link.continuation.yield(.connected(socketID: "me", partnerSockets: 0))
        try await harness.until { harness.link.sent.last?.place == .chat(.couple) }

        harness.model.callCover = .fullScreen
        #expect(harness.link.sent.last == PresenceRelayMessage.Body(from: "me", here: true, place: .call))
        harness.model.isHere = false
        #expect(harness.link.sent.last == PresenceRelayMessage.Body(from: "me", here: false, place: nil))
    }
}

/// Every screen asks whether the partner is in it. The app's presence answers whenever it knows where
/// they are, and the screen's own room or heartbeat answers otherwise.
@MainActor
struct PartnerPlaceTests {
    @Test func theAppsPresenceDecidesWheneverItKnowsWhereThePartnerIs() {
        let place = PartnerPlace()
        #expect(place.isHere(in: .ludo, inGame: true))

        let ludoChat = GameChatSubject(coupleID: UUID(), kind: .ludo)
        place.update(.here(PartnerPresence(place: .chat(.game(ludoChat)))))
        #expect(place.isHere(in: .ludo, inGame: false))
        #expect(!place.isHere(in: .mindMeld, inGame: true))

        place.update(.away(since: nil))
        #expect(!place.isHere(in: .ludo, inGame: true))

        place.update(.here(PartnerPresence(place: .tab(.games))))
        #expect(!place.isHere(in: .ludo, inGame: true))

        place.update(.here(PartnerPresence(place: .call)))
        #expect(!place.isAt(.tab(.us), roomSays: true))
        place.update(.here(PartnerPresence(place: .tab(.us))))
        #expect(place.isAt(.tab(.us), roomSays: false))
        // The first day's drawing runs outside the tabs, where no app presence says the partner is here.
        place.update(.away(since: nil))
        #expect(place.isAt(.drawing, roomSays: true))

        place.update(.here(PartnerPresence(place: nil)))
        #expect(place.isHere(in: .ludo, inGame: true))
        place.update(.hidden)
        #expect(!place.isHere(in: .ludo, inGame: false))
    }
}

@MainActor
final class PresenceHarness {
    let gateway: FakePresenceGateway
    let model: PartnerPresenceModel
    var readings: AsyncStream<PartnerPresenceReading?>.Continuation { gateway.continuation }
    var link: FakePresenceLink { gateway.links[max(gateway.openedLinks - 1, 0)] }

    init(
        metDuration: Duration = .seconds(2), avatarVisibility: PresenceAvatarVisibility? = nil,
        partnerSeesYouMark: PartnerSeesYouMark? = nil
    ) {
        gateway = FakePresenceGateway()
        model = PartnerPresenceModel(
            gateway: gateway, avatarVisibility: avatarVisibility, partnerSeesYouMark: partnerSeesYouMark,
            metDuration: metDuration)
    }

    func start(coupleID: UUID = UUID()) -> Task<Void, Never> {
        let model = model
        return Task { await model.run(coupleID: coupleID) }
    }

    func until(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }
}

final class FakePresenceGateway: PartnerPresenceGateway, @unchecked Sendable {
    /// Each run reads its own stream and opens its own link, as the live gateway does.
    private var continuations: [AsyncStream<PartnerPresenceReading?>.Continuation] = []
    /// The stream the next run reads.
    private var pending = AsyncStream<PartnerPresenceReading?>.makeStream()
    private(set) var links: [FakePresenceLink]
    private(set) var openedLinks = 0

    @MainActor init() {
        links = [FakePresenceLink()]
    }

    /// The stream of the newest run, or of the run about to start.
    var continuation: AsyncStream<PartnerPresenceReading?>.Continuation {
        continuations.last ?? pending.continuation
    }

    func setInApp(_: Bool, isDrawing _: Bool, memoryPhoto _: MemoryPhotoPlace?) {}
    func setShowsPresence(_ shows: Bool) -> Bool { shows }

    func readings(coupleID _: UUID) -> AsyncStream<PartnerPresenceReading?> {
        let current = pending
        continuations.append(current.continuation)
        pending = AsyncStream.makeStream()
        return current.stream
    }

    @MainActor func openRelay(coupleID _: UUID) -> (any PresenceRelayLink)? {
        if openedLinks == links.count { links.append(FakePresenceLink()) }
        openedLinks += 1
        return links[openedLinks - 1]
    }
}

@MainActor
final class FakePresenceLink: PresenceRelayLink {
    let events: AsyncStream<PresenceRelayEvent>
    let continuation: AsyncStream<PresenceRelayEvent>.Continuation
    private(set) var sent: [PresenceRelayMessage.Body] = []

    init() {
        (events, continuation) = AsyncStream.makeStream()
    }

    private(set) var isClosed = false

    func send(_ body: PresenceRelayMessage.Body) { sent.append(body) }
    func close() { isClosed = true }
}
