import Foundation
import PencilKit
import Testing
@testable import PaeoniaApp

/// What the partner is really doing: the role each phone announces, how the
/// screens read the partner's role, and the hand-off from a result to the next drawing.
@MainActor
struct DrawAndGuessPresenceTests {
    private func environment(_ state: RemoteDrawAndGuessState) -> GamesTestEnvironment {
        GamesTestEnvironment(state: state)
    }

    private func pick(
        turn: UUID,
        choices: [RemoteDrawAndGuessChoice]? = GameFixture.choices
    ) -> RemoteDrawAndGuessState {
        GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .choosingWord, turn: turn, roundID: nil),
            choices: choices
        )
    }

    /// Robin solved the drawing and has already started the next one.
    private var partnerDrawsNext: RemoteDrawAndGuessState {
        GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .drawing, turn: GameFixture.me, roundID: GameFixture.nextRoundID),
            round: GameFixture.round(id: GameFixture.nextRoundID, state: .drawing, drawer: GameFixture.partner),
            recentRounds: [
                GameFixture.round(state: .solved, drawer: GameFixture.me, hasDrawing: true, solveMs: 9_000),
            ]
        )
    }

    private func announcedRole(for state: RemoteDrawAndGuessState) async -> WidgetLivePresence.Role {
        let (room, _) = makeOfflineLiveRoom()
        let viewModel = environment(state).viewModel(live: room)
        await viewModel.reload()
        return room.role
    }

    // MARK: The role this phone announces

    @Test func eachPhaseAnnouncesWhatTheScreenIsDoing() async {
        #expect(await announcedRole(for: pick(turn: GameFixture.me)) == .choosing)
        #expect(await announcedRole(for: pick(turn: GameFixture.partner)) == .present)

        let drawing = GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .drawing, turn: GameFixture.partner),
            round: GameFixture.round(state: .drawing, drawer: GameFixture.me)
        )
        #expect(await announcedRole(for: drawing) == .drawing)

        let waitingForDrawing = GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .drawing, turn: GameFixture.me),
            round: GameFixture.round(state: .drawing, drawer: GameFixture.partner)
        )
        #expect(await announcedRole(for: waitingForDrawing) == .watching)

        let guessing = GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .guessing, turn: GameFixture.me),
            round: GameFixture.round(state: .guessing, drawer: GameFixture.partner, hasDrawing: true)
        )
        #expect(await announcedRole(for: guessing) == .watching)
    }

    @Test func theDrawerStaysDrawingAfterDoneAndGoesToResultWhenTheRoundEnds() async {
        let sent = GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .guessing, turn: GameFixture.partner),
            round: GameFixture.round(state: .guessing, drawer: GameFixture.me, hasDrawing: true)
        )
        #expect(await announcedRole(for: sent) == .drawing)

        let solved = GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .choosingWord, turn: GameFixture.partner),
            round: GameFixture.round(state: .solved, drawer: GameFixture.me, hasDrawing: true, solveMs: 9_000)
        )
        #expect(await announcedRole(for: solved) == .result)
    }

    // MARK: What this phone reads from the partner

    @Test func thePartnersRoleDecidesWhatTheScreenSays() async {
        let (room, connection) = makeOfflineLiveRoom()
        let viewModel = environment(pick(turn: GameFixture.partner)).viewModel(live: room)
        await viewModel.reload()
        connection.onMessage?(WidgetLiveMessage(type: .welcome, id: "me", peers: 1))

        let expected: [(String, DrawAndGuessPartnerPresence)] = [
            ("present", .here),
            ("result", .result),
            ("choosing", .choosing),
            ("watching", .watching),
            ("drawing", .drawing),
        ]
        for (role, presence) in expected {
            connection.onMessage?(WidgetLiveMessage(type: .hello, from: "partner", role: role))
            viewModel.recompute()
            #expect(viewModel.partnerPresence == presence)
        }

        connection.onMessage?(WidgetLiveMessage(type: .left, id: "partner"))
        viewModel.recompute()
        #expect(viewModel.partnerPresence == .away)
    }

    // MARK: The sent drawing

    @Test func theSentLineHasThreeStates() {
        let seen = Date(timeIntervalSince1970: 1)
        #expect(DrawAndGuessSentStatus.make(partner: .watching, guesserFirstSeenAt: nil) == .looking)
        #expect(DrawAndGuessSentStatus.make(partner: .watching, guesserFirstSeenAt: seen) == .looking)
        #expect(DrawAndGuessSentStatus.make(partner: .away, guesserFirstSeenAt: seen) == .seen)
        #expect(DrawAndGuessSentStatus.make(partner: .result, guesserFirstSeenAt: seen) == .seen)
        #expect(DrawAndGuessSentStatus.make(partner: .away, guesserFirstSeenAt: nil) == .notSeen)
        // Still on the last result, or just in the game: the drawing has not been seen.
        #expect(DrawAndGuessSentStatus.make(partner: .result, guesserFirstSeenAt: nil) == .notSeen)
        #expect(DrawAndGuessSentStatus.make(partner: .here, guesserFirstSeenAt: nil) == .notSeen)
    }

    @Test func aDrawingStillOnThisPhoneIsNeverCalledSeen() {
        let seen = Date(timeIntervalSince1970: 1)
        let status = { (partner: DrawAndGuessPartnerPresence, seenAt: Date?, isWatchingLive: Bool) in
            DrawAndGuessSentStatus.make(
                partner: partner, guesserFirstSeenAt: seenAt,
                isPartnerWatchingLive: isWatchingLive, isWaitingToSend: true
            )
        }
        // Without a look at the strokes, "watching" on the partner's phone is about something else.
        #expect(status(.watching, nil, false) == .notSent)
        // The partner follows the strokes live, before the finished drawing leaves this phone.
        #expect(status(.watching, nil, true) == .looking)
        #expect(status(.watching, seen, false) == .looking)
        // They saw some of it live and left. The finished drawing is still here.
        #expect(status(.away, seen, false) == .notSent)
    }

    @Test func theDrawerKnowsThePartnerWatchesLiveOnlyAfterSendingThemTheWholeCanvas() {
        let connection = WidgetLiveConnection(coupleID: DeveloperScenarioFixture.coupleID, ticketProvider: { _ in nil })
        let room = WidgetLiveDrawing(connection: connection, spot: .place(.game(.drawAndGuess)), role: .drawing)
        let canvas = PKCanvasView()
        room.attach(to: canvas)
        room.currentDrawing = { GameFixture.umbrella() }
        let askForCanvas = WidgetLiveMessage(type: .hello, needsCanvas: true, from: "partner", role: "watching")

        connection.onMessage?(WidgetLiveMessage(type: .welcome, id: "me", peers: 1))
        connection.onMessage?(WidgetLiveMessage(type: .hello, from: "partner", role: "watching"))
        #expect(room.partnerActivity == .watching)
        #expect(!room.hasSentCanvasToPartner)

        connection.onMessage?(askForCanvas)
        #expect(room.hasSentCanvasToPartner)

        // The partner comes back on a new socket and has to ask again.
        connection.onMessage?(WidgetLiveMessage(type: .joined))
        #expect(!room.hasSentCanvasToPartner)
        connection.onMessage?(askForCanvas)
        connection.onMessage?(WidgetLiveMessage(type: .left, id: "partner"))
        #expect(!room.hasSentCanvasToPartner)
    }

    // MARK: Watch the partner draw

    @Test func theResultOffersWatchingWhenThePartnerAlreadyDrawsTheNextRound() async {
        let env = environment(partnerDrawsNext)
        let viewModel = env.viewModel()
        await viewModel.reload()

        #expect(viewModel.phase == .reveal)
        #expect(viewModel.round?.id == GameFixture.roundID)
        #expect(viewModel.partnerNextRound == .drawing)

        // Tapping the button marks the result as seen.
        await viewModel.continueFromReveal()

        #expect(viewModel.partnerNextRound == nil)
        #expect(viewModel.phase == .waitingForDrawing)
        #expect(viewModel.round?.id == GameFixture.nextRoundID)
    }
}
