import Foundation
import Testing
@testable import PaeoniaApp

/// A live connection that keeps the game messages sent on it and feeds the game
/// messages a test hands it, instead of opening a socket.
@MainActor
final class StoryChainRecordingConnection: WidgetLiveConnection {
    private(set) var sentGameData: [Data] = []

    init() {
        super.init(coupleID: UUID(), ticketProvider: { _ in nil })
    }

    override func start() {}

    override func stop() {}

    override func send(_: WidgetLiveMessage) {}

    override func send(gameData: Data) {
        sentGameData.append(gameData)
    }

    var sentMessages: [StoryChainLiveMessage] {
        sentGameData.compactMap {
            guard let envelope = try? JSONDecoder().decode(GameLiveEnvelope<StoryChainRoomMessage>.self, from: $0),
                  case let .draft(draft) = envelope.message else { return nil }
            return draft
        }
    }

    /// The partner's phone sent this message.
    func receive(_ message: StoryChainLiveMessage) {
        let data = try? JSONEncoder().encode(GameLiveEnvelope(
            game: StoryChainRoomMessage.game,
            message: StoryChainRoomMessage.draft(message)
        ))
        receive(gameData: data ?? Data())
    }

    /// The partner joined the room and says what its screen shows.
    func partnerJoins(role: String) {
        onMessage?(WidgetLiveMessage(type: .welcome, id: "me", peers: 1))
        onMessage?(WidgetLiveMessage(type: .hello, from: "partner", role: role))
    }
}

/// Everything a Story Chain test needs, in memory. The signed-in person is
/// `Fixture.me`, named Alex, and the partner is Robin.
@MainActor
struct StoryChainTestEnvironment {
    typealias Fixture = StoryChainFixture

    static let participants = GameParticipants(
        currentUserID: Fixture.me,
        coupleID: Fixture.couple,
        partnerName: "Robin",
        currentName: "Alex"
    )

    /// Presence and invites go through the shared Games gateway.
    let gateway = ScriptedGamesGateway()
    let storyGateway = ScriptedStoryChainDataGateway()
    let cache: FileStoryChainCache
    let gamesCache: FileGamesCache
    let pending = InMemoryPendingSyncOperationRepository()
    let operations = DeveloperScenarioOperationProvider()
    let clock = SimClock(start: GameFixture.now)
    let connection = StoryChainRecordingConnection()
    let room: WidgetLiveDrawing

    init(
        state: RemoteStoryChainState?,
        settings: RemoteGameSettings? = Fixture.settings(),
        presence: [RemoteGamePresence] = []
    ) {
        cache = FileStoryChainCache.inMemory(state: state, ownerUserID: Fixture.me)
        gamesCache = FileGamesCache.inMemory(
            overview: RemoteGamesOverview(
                userID: Fixture.me,
                partnerUserID: Fixture.partner,
                coupleID: Fixture.couple,
                settings: settings,
                presence: presence
            ),
            ownerUserID: Fixture.me
        )
        room = WidgetLiveDrawing(
            connection: connection,
            spot: .place(.game(.storyChain)),
            role: .present,
            presence: WidgetLivePresence(countsLatestHelloOnly: true)
        )
    }

    func dependencies() -> GamesDependencies {
        let room = room
        let clock = clock
        return GamesDependencies(
            gateway: gateway,
            cache: gamesCache,
            pendingOperationStore: pending,
            operationProvider: operations,
            drawingStore: InMemoryGameDrawingStore(),
            drawingTransfer: ScriptedDrawingTransfer(),
            makeLive: { _ in nil },
            now: { clock.now },
            favorites: .inMemory(),
            storyChainGateway: storyGateway,
            storyChainCache: cache,
            makeStoryChainLive: { _ in room }
        )
    }

    /// The heartbeat and the tick sleep for an hour, so they stay out of the way.
    func viewModel(liveSendInterval: Duration = .milliseconds(30)) -> StoryChainViewModel {
        StoryChainViewModel(
            dependencies: dependencies(),
            participants: Self.participants,
            heartbeatInterval: .seconds(3_600),
            tickInterval: .seconds(3_600),
            liveSendInterval: liveSendInterval
        )
    }

    func hubModel() -> StoryChainHubModel {
        StoryChainHubModel(dependencies: dependencies())
    }

    /// The operations still waiting, by kind.
    func queued(_ kind: SyncPendingOperationKind) async -> [PendingSyncOperationSnapshot] {
        (try? await pending.inFlightOperations(ownerUserID: Fixture.me, kind: kind)) ?? []
    }

    func queuedLines() async -> [StoryChainQueuedLine] {
        await queued(.storyChainAddLine).compactMap { operation in
            operation.requestData.flatMap { try? JSONDecoder().decode(StoryChainQueuedLine.self, from: $0) }
        }
    }

    func queuedNames() async -> [StoryChainQueuedName] {
        await queued(.storyChainNameStory).compactMap { operation in
            operation.requestData.flatMap { try? JSONDecoder().decode(StoryChainQueuedName.self, from: $0) }
        }
    }

    func queuedStarts() async -> [StoryChainQueuedStart] {
        await queued(.storyChainStartStory).compactMap { operation in
            operation.requestData.flatMap { try? JSONDecoder().decode(StoryChainQueuedStart.self, from: $0) }
        }
    }

    func queuedSeenMarks() async -> [UUID] {
        await queued(.storyChainMarkSeen).compactMap { operation in
            operation.requestData
                .flatMap { try? JSONDecoder().decode(StoryChainSeenPayload.self, from: $0) }?.storyID
        }
    }

    // MARK: States

    static func line(
        _ number: Int,
        by author: UUID,
        text: String? = nil,
        dare: String? = nil,
        id: UUID = UUID()
    ) -> RemoteStoryLine {
        RemoteStoryLine(
            id: id,
            number: number,
            authorUserID: author,
            text: text ?? "Line \(number).",
            dareWord: dare,
            createdAt: Fixture.now.addingTimeInterval(Double(number) * 60)
        )
    }

    /// A story being written. `turn` writes the next line.
    static func writing(
        turn: UUID,
        lines: [RemoteStoryLine],
        opening: String? = nil,
        words: [RemoteStoryDareWord]? = nil,
        version: Int = 1
    ) -> RemoteStoryChainState {
        Fixture.state(
            Fixture.game(.writing, turn: turn, version: version),
            current: Fixture.story(.writing, lines: lines, opening: opening),
            words: words
        )
    }

    /// The story is written to its last line and `turn` gives it a title.
    static func titling(turn: UUID, lines: [RemoteStoryLine]) -> RemoteStoryChainState {
        Fixture.state(Fixture.game(.titling, turn: turn), current: Fixture.story(.titling, lines: lines))
    }

    /// The partner writes line 2 after my line 1.
    static func waitingOnPartner() -> StoryChainTestEnvironment {
        StoryChainTestEnvironment(state: writing(turn: Fixture.partner, lines: [line(1, by: Fixture.me)]))
    }

    /// I write line 2 after the partner's line 1.
    static func myTurnAfterPartner() -> StoryChainTestEnvironment {
        StoryChainTestEnvironment(state: writing(turn: Fixture.me, lines: [line(1, by: Fixture.partner)]))
    }

    /// My turn to start a story, with the openings the server offers.
    static func choosing(openings: [RemoteStoryOpening]?) -> StoryChainTestEnvironment {
        let game = Fixture.game(.choosingOpening, turn: Fixture.me, current: nil, stories: 0)
        return StoryChainTestEnvironment(state: Fixture.state(game, openings: openings))
    }

    static let openings = [
        RemoteStoryOpening(openingID: "en-key", text: "A key opened nothing in town."),
        RemoteStoryOpening(openingID: "en-bus", text: "The last bus left without a driver."),
        RemoteStoryOpening(openingID: "en-cat", text: "Every cat on the street looked up at once."),
    ]

    static let words = [
        RemoteStoryDareWord(wordID: "en-lantern", word: "lantern"),
        RemoteStoryDareWord(wordID: "en-ladder", word: "ladder"),
        RemoteStoryDareWord(wordID: "en-harbor", word: "harbor"),
    ]
}

/// A move saved on the phone shows before the server hears of it.
@MainActor
struct StoryChainViewModelTests {
    private typealias Fixture = StoryChainFixture
    private typealias Env = StoryChainTestEnvironment

    @Test func aMoveSavedOnThePhoneCountsBeforeTheServerHearsOfIt() async {
        let environment = Env(state: Env.writing(turn: Fixture.me, lines: [Env.line(1, by: Fixture.partner)]))
        let viewModel = environment.viewModel()
        await viewModel.reload()
        #expect(!viewModel.sendState.isWaiting)

        viewModel.draft = "The door was open."
        await viewModel.sendLine()

        #expect(viewModel.phase == .waitingForLine)
        #expect(viewModel.sendState.isWaiting)
        #expect(viewModel.page.lines.count == 2)
        #expect(viewModel.page.lines.last?.isMine == true)
    }
}
