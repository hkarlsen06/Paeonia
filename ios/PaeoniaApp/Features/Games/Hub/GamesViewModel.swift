import Observation
import SwiftUI

/// The Games tab: first-time setup, the hub, and the couple's game settings.
///
/// It reads the Games cache, which the live feeds keep current, so the hub shows
/// the last state at launch and offline. The settings and who has which game
/// open come from the shared overview. Each built game is in `games`.
@Observable
final class GamesViewModel {
    enum Screen: Equatable {
        /// Nothing cached yet and the first read has not finished.
        case loading
        /// Nothing cached and the first read failed, for this reason.
        case unavailable(PaeoniaFailure)
        case hub
    }

    /// The steps before this person's first game, in one sheet over the hub.
    enum IntroStep {
        /// The couple has not chosen a play style and language.
        case setup
        /// The partner chose first. Shows what they picked once.
        case partnerPicked(RemoteGameSettings)
        /// The canvas for the mark on this person's pieces, before their first board game.
        case mark(BoardMarkEditorModel)
    }

    var screen: Screen = .loading
    var settings: RemoteGameSettings?
    /// The setup and settings screens edit these.
    var draftPlayStyle: GamePlayStyle = .against
    var draftLanguage: GameLanguage = .preferred()
    var isSavingSettings = false
    var notice: GamesNotice?
    /// The first-time step on screen while a game waits to open.
    var introStep: IntroStep?
    /// A screen to push now. The Games tab pushes it and clears this.
    var destinationToOpen: GamesDestination?
    private(set) var partnerName: String
    /// The built games the partner has open right now, freshest first.
    private(set) var partnerGameKinds: [GameKind] = []
    /// When either partner last had each game open. A game neither ever opened is missing.
    private(set) var lastPlayed: [GameKind: Date] = [:]
    /// The days both partners played, for the hub's header.
    private(set) var playDays = RemoteGamePlayDays()
    /// The games this person put aside with "Not now", from the overview and from taps
    /// still on their way to the server. They stay out of "Right now" while it is their turn.
    private var hiddenKinds: Set<GameKind> = []

    // MARK: - Built games

    // Each built game adds its hub model here and to `games`.
    let drawAndGuess: DrawAndGuessHubModel
    let storyChain: StoryChainHubModel
    let mindMeld: MindMeldHubModel
    let piccante: PiccanteHubModel
    let consensio: ConsensioHubModel
    let guessMySpot: GuessMySpotHubModel
    let exquisiteCorpse: ExquisiteCorpseHubModel
    let connectFour: BoardGameHubModel<ConnectFourBoard>
    let dotsAndBoxes: BoardGameHubModel<DotsAndBoxesBoard>
    let ultimateTicTacToe: BoardGameHubModel<UltimateTicTacToeBoard>
    let ludo: BoardGameHubModel<LudoBoard>

    /// The built games, in `GameKind` order. A kind that is not here shows nowhere.
    var games: [any GameHubModel] {
        [
            ludo, drawAndGuess, connectFour, mindMeld, consensio, guessMySpot, dotsAndBoxes, ultimateTicTacToe,
            piccante, storyChain, exquisiteCorpse,
        ]
    }

    var historyDrawings: GameHistoryDrawings {
        GameHistoryDrawings(store: dependencies.drawingStore, transfer: dependencies.drawingTransfer)
    }

    private let dependencies: GamesDependencies
    private var participants: GameParticipants
    private var overview: RemoteGamesOverview?
    private var hasLoaded = false
    private var overviewFailure: PaeoniaFailure?
    /// The step the next opened game shows first, or nil when there is none.
    private var neededIntro: IntroStep?
    /// The game that opens when the first-time steps end.
    private var destinationAfterIntro: GamesDestination?
    /// "Not now" taps the overview has not answered yet.
    private var hidingKinds: Set<GameKind> = []
    /// This phone has read this person's marks, and they have none.
    private var markIsMissing = false

    init(dependencies: GamesDependencies, drawAndGuess: DrawAndGuessViewModel? = nil) {
        self.dependencies = dependencies
        participants = GameParticipants()
        partnerName = ""
        self.drawAndGuess = DrawAndGuessHubModel(dependencies: dependencies, game: drawAndGuess)
        storyChain = StoryChainHubModel(dependencies: dependencies)
        mindMeld = MindMeldHubModel(dependencies: dependencies)
        piccante = PiccanteHubModel(dependencies: dependencies)
        consensio = ConsensioHubModel(dependencies: dependencies)
        guessMySpot = GuessMySpotHubModel(dependencies: dependencies)
        exquisiteCorpse = ExquisiteCorpseHubModel(dependencies: dependencies)
        connectFour = ConnectFourGame.hubModel(dependencies: dependencies)
        dotsAndBoxes = DotsAndBoxesGame.hubModel(dependencies: dependencies)
        ultimateTicTacToe = UltimateTicTacToeGame.hubModel(dependencies: dependencies)
        ludo = LudoGame.hubModel(dependencies: dependencies)
    }

    /// The hub's full cards: the games the partner is in, then the games waiting for
    /// this person, played most recently first.
    var hubFeaturedGames: [any GameHubModel] {
        Self.featuredOrder(
            games.map(\.kind),
            partnerGames: partnerGameKinds,
            yourTurn: yourTurnKinds,
            lastPlayed: lastPlayed
        ).compactMap { game($0) }
    }

    /// The game the partner opened most recently, while they have it open. The
    /// Us tab shows its card.
    var partnerGame: (any GameHubModel)? {
        partnerGameKinds.first.flatMap { game($0) }
    }

    func game(_ kind: GameKind) -> (any GameHubModel)? {
        games.first { $0.kind == kind }
    }

    func partnerIsHere(in kind: GameKind) -> Bool {
        partnerGameKinds.contains(kind)
    }

    /// The screen for a destination, from the game that owns it.
    func screen(for destination: GamesDestination) -> AnyView? {
        games.lazy.compactMap { $0.screen(for: destination) }.first
    }

    var currentUserID: UUID? {
        participants.currentUserID
    }

    func configure(participants newParticipants: GameParticipants) {
        let userChanged = participants.currentUserID != newParticipants.currentUserID
        participants = newParticipants
        partnerName = newParticipants.partnerName
        for game in games {
            game.configure(participants: newParticipants)
        }
        if userChanged {
            hasLoaded = false
            overview = nil
            overviewFailure = nil
            partnerGameKinds = []
            lastPlayed = [:]
            playDays = RemoteGamePlayDays()
            hiddenKinds = []
            hidingKinds = []
            markIsMissing = false
            screen = .loading
        }
    }

    func setLocalChangeSyncHandler(_ handler: (@MainActor @Sendable () async -> Void)?) {
        for game in games {
            game.setLocalChangeSyncHandler(handler)
        }
    }

}

extension GamesViewModel {
    // MARK: - Reading

    /// Reads the cache, and the server when the cache is empty.
    func load() async {
        await reload()
        if overview == nil {
            await refresh()
        }
        if let userID = currentUserID {
            await updateMarkIsMissing(userID: userID, fetching: true)
        }
    }

    func reload() async {
        guard let userID = currentUserID else { return }
        let document = await dependencies.cache.document(ownerUserID: userID)
        guard currentUserID == userID else { return }
        overview = document.overview
        hasLoaded = true
        let newPartnerGameKinds = Self.partnerGames(in: overview, sighting: PartnerPlace.shared.sighting)
            .filter { game($0) != nil }
        if partnerGameKinds != newPartnerGameKinds {
            partnerGameKinds = newPartnerGameKinds
        }
        updatePlayHistory()
        updateHiddenKinds()
        if settings != overview?.settings {
            settings = overview?.settings
            if let settings {
                draftPlayStyle = settings.playStyle
                draftLanguage = settings.language
            }
        }
        for game in games {
            await game.reload()
            let gameNotice = await game.takeNotice()
            if notice == nil, let gameNotice {
                notice = gameNotice
            }
        }
        await updateMarkIsMissing(userID: userID, fetching: false)
        updateScreen(userID: userID)
    }

    /// Reads the server's overview and every game's state once and caches them.
    func refresh() async {
        guard let userID = currentUserID else { return }
        do {
            let gateway = dependencies.gateway
            _ = try await dependencies.cache.fetchOverview(from: gateway, ownerUserID: userID)
            guard currentUserID == userID, !Task.isCancelled else { return }
            overviewFailure = nil
            await reload()
        } catch {
            guard currentUserID == userID else { return }
            await reload()
            // A read that was cancelled (the tab changed under it) says nothing about the network.
            if overview == nil, hasLoaded, !Task.isCancelled, !(error is CancellationError),
               (error as? URLError)?.code != .cancelled {
                overviewFailure = PaeoniaFailure(error)
                screen = .unavailable(PaeoniaFailure(error))
            }
        }
        guard currentUserID == userID, !Task.isCancelled, overview != nil else { return }
        await refreshGames(userID: userID)
    }

    /// Reads games' state in small waves so pull-to-refresh does not fire 11 concurrent
    /// HTTP queries at once onto a weak cellular link.
    private func refreshGames(userID: UUID) async {
        // Tasks on the main actor, because a hub model can't cross to a task group's child.
        let batchSize = 3
        for start in stride(from: 0, to: games.count, by: batchSize) {
            guard currentUserID == userID, !Task.isCancelled else { return }
            let batch = games[start..<min(start + batchSize, games.count)]
            let refreshes = batch.map { game in Task { await game.refresh() } }
            for refresh in refreshes { await refresh.value }
        }
        guard currentUserID == userID, !Task.isCancelled else { return }
        await reload()
    }

    private func updateScreen(userID: UUID) {
        guard hasLoaded else {
            screen = .loading
            return
        }
        guard let settings else {
            neededIntro = .setup
            if overview != nil {
                screen = .hub
            } else if let overviewFailure {
                screen = .unavailable(overviewFailure)
            } else {
                screen = .loading
            }
            return
        }
        // Whoever chose them has seen them. The server keeps who else has.
        neededIntro = settings.seenByUserIDs.contains(userID) || settings.updatedByUserID == userID
            ? nil
            : .partnerPicked(settings)
        screen = .hub
    }

    // MARK: - Opening

    /// Opens a screen from the hub, Home or a notification. The hub shows every
    /// game before anyone sets anything up, so the first game opened shows the
    /// first-time steps, and the game opens after them.
    func open(_ destination: GamesDestination) {
        guard screen == .hub else { return }
        if case .game = destination, let neededIntro {
            destinationAfterIntro = destination
            introStep = neededIntro
        } else if asksForMark(before: destination) {
            destinationAfterIntro = destination
            askForMark()
        } else {
            destinationToOpen = destination
        }
    }

    /// The game's screen can open now, without first-time steps before it.
    func opensDirectly(_ kind: GameKind) -> Bool {
        screen == .hub && neededIntro == nil && game(kind) != nil
    }

    /// "Change" on what the partner picked switches the sheet to the setup step,
    /// which starts from the partner's choices.
    func changePartnerPicked() {
        guard case .partnerPicked = introStep else { return }
        introStep = .setup
    }

    /// The sheet closed. Closing the mark step still opens the game, because the
    /// mark can wait. Closing an earlier step leaves the person on the hub.
    func introDismissed() {
        if case .mark = introStep {
            destinationToOpen = destinationAfterIntro
        }
        introStep = nil
        destinationAfterIntro = nil
    }

    /// After the settings, a board game asks for a mark first. Any other game opens.
    private func finishIntro() {
        guard introStep != nil else { return }
        if asksForMark(before: destinationAfterIntro) {
            askForMark()
        } else {
            destinationToOpen = destinationAfterIntro
            introStep = nil
            destinationAfterIntro = nil
        }
    }

    /// A board game, for someone without a mark whom this phone has not asked yet. It
    /// asks once, so someone who skips it is not asked again. Until the phone has read
    /// the marks, the game opens without asking.
    private func asksForMark(before destination: GamesDestination?) -> Bool {
        guard case let .game(kind)? = destination, boardGameKinds.contains(kind), markIsMissing,
              currentUserID != nil else { return false }
        return !dependencies.markPrompt.wasShown()
    }

    private var boardGameKinds: Set<GameKind> {
        [connectFour.kind, dotsAndBoxes.kind, ultimateTicTacToe.kind, ludo.kind]
    }

    private func askForMark() {
        guard let userID = currentUserID else { return }
        dependencies.markPrompt.recordShown()
        introStep = .mark(markEditor(savedMark: nil, userID: userID))
    }

    // MARK: - Settings

    /// Saves the first choices, then asks for a mark or opens the requested game.
    func finishSetup() async {
        if await saveSettings(playStyle: draftPlayStyle, language: draftLanguage) {
            finishIntro()
        }
    }

    /// Saves a change from the settings sheet. Returns whether it saved.
    @discardableResult
    func saveSettings(playStyle: GamePlayStyle, language: GameLanguage) async -> Bool {
        guard !isSavingSettings, let userID = currentUserID else { return false }
        isSavingSettings = true
        defer { isSavingSettings = false }
        do {
            _ = try await dependencies.gateway.setSettings(playStyle: playStyle, language: language)
        } catch {
            notice = .couldNotSaveSettings(PaeoniaFailure(error))
            return false
        }
        _ = try? await dependencies.cache.fetchOverview(from: dependencies.gateway, ownerUserID: userID)
        await reload()
        // The games read the new settings after the sheet closes.
        Task { await refreshGames(userID: userID) }
        return true
    }

    /// Open the game before the first network wait. If the acknowledgment fails,
    /// the next game will show the partner's choices again.
    func acknowledgePartnerPicked() async {
        guard case .partnerPicked = introStep, let userID = currentUserID else { return }
        finishIntro()
        guard (try? await dependencies.gateway.markSettingsSeen()) != nil, currentUserID == userID else { return }
        _ = try? await dependencies.cache.fetchOverview(from: dependencies.gateway, ownerUserID: userID)
        guard currentUserID == userID else { return }
        await reload()
    }

    func clearNotice() {
        notice = nil
    }
}

extension GamesViewModel {
    /// What a game's card needs from the tab. Only a hub card that is under "Right now"
    /// because it waits for this person offers "Not now".
    func cardContext(for kind: GameKind, isOnHub: Bool) -> GameHubCardContext {
        let partnerIsHere = partnerIsHere(in: kind)
        let canHide = isOnHub && !partnerIsHere && yourTurnKinds.contains(kind)
        return GameHubCardContext(
            partnerName: partnerName,
            partnerIsHere: partnerIsHere,
            isOnHub: isOnHub,
            hide: canHide ? { [weak self] in self?.hide(kind) } : nil
        )
    }

    /// "Not now" on a game waiting for this person. The card moves to the grid at once.
    /// The server keeps it there until the partner moves or something new arrives. When
    /// the server can't be reached, the card comes back and a banner says so.
    func hide(_ kind: GameKind) {
        guard let userID = currentUserID, !hidingKinds.contains(kind) else { return }
        hidingKinds.insert(kind)
        updateHiddenKinds()
        Task {
            do {
                try await dependencies.gateway.hideWaitingGame(kind)
                _ = try? await dependencies.cache.fetchOverview(from: dependencies.gateway, ownerUserID: userID)
            } catch {
                notice = .couldNotHideGame(PaeoniaFailure(error))
            }
            guard currentUserID == userID else { return }
            hidingKinds.remove(kind)
            await reload()
        }
    }

    /// The one full card while nothing waits under "Right now".
    var hubTodaysPick: (any GameHubModel)? {
        guard overview != nil, hubFeaturedGames.isEmpty else { return nil }
        return Self.todaysPick(
            games.map(\.kind),
            today: playDays.today
        ).flatMap { game($0) }
    }

    /// The hub's grid of small cards: every other game, played most recently first.
    var hubGridGames: [any GameHubModel] {
        let full = hubFeaturedGames.map(\.kind) + [hubTodaysPick?.kind].compactMap { $0 }
        return Self.recentFirst(games.map(\.kind).filter { !full.contains($0) }, lastPlayed: lastPlayed)
            .compactMap { game($0) }
    }

    /// When each game was last played and the days played together, from the overview.
    private func updatePlayHistory() {
        let newLastPlayed = Self.lastPlayed(in: overview)
        if lastPlayed != newLastPlayed {
            lastPlayed = newLastPlayed
        }
        let newPlayDays = overview?.playDays ?? RemoteGamePlayDays()
        if playDays != newPlayDays {
            playDays = newPlayDays
        }
    }

    private func updateHiddenKinds() {
        let newHiddenKinds = Set(overview?.hiddenKinds ?? []).union(hidingKinds)
        if hiddenKinds != newHiddenKinds {
            hiddenKinds = newHiddenKinds
        }
    }

    /// The games waiting for this person that they have not put aside.
    var yourTurnKinds: Set<GameKind> {
        Set(games.filter(\.isYourTurn).map(\.kind)).subtracting(hiddenKinds)
    }

    /// What each game has for this person, for the full call screen. A turn in a game put aside with
    /// "Not now" is left out, as `yourTurnKinds` leaves it out. Nil until the first read has finished,
    /// so the games the cache already held at launch are not news.
    var needs: [GameKind: GameNeed]? {
        guard screen == .hub else { return nil }
        var needs: [GameKind: GameNeed] = [:]
        for game in games {
            guard let need = game.need else { continue }
            if need == .yourTurn, hiddenKinds.contains(game.kind) { continue }
            needs[game.kind] = need
        }
        return needs
    }

    /// The needs whose turn the server has timed, which the open app tells about.
    var waits: [GameKind: GameWait]? {
        needs.map { needs in
            games.reduce(into: [:]) { waits, game in
                guard let need = needs[game.kind], let turn = game.turn else { return }
                waits[game.kind] = GameWait(need: need, turn: turn)
            }
        }
    }
}

extension GamesViewModel {
    /// The sheet for this person's mark, shared by every board game. A phone that
    /// has never read the marks asks the server first, so a saved mark is not
    /// shown as missing.
    func makeMarkEditor() async -> BoardMarkEditorModel? {
        guard let userID = currentUserID else { return nil }
        let cache = dependencies.boardGamesCache
        var marks = await cache.document(ownerUserID: userID).marks
        if marks == nil {
            _ = try? await cache.fetchMarks(from: dependencies.boardGamesGateway, ownerUserID: userID)
            marks = await cache.document(ownerUserID: userID).marks
        }
        guard currentUserID == userID else { return nil }
        return markEditor(savedMark: marks?.mine, userID: userID)
    }

    /// Whether this person has no mark, from the marks on this phone. Only the board
    /// screens follow the marks, so before the first board game the hub reads them once.
    private func updateMarkIsMissing(userID: UUID, fetching: Bool) async {
        guard !dependencies.markPrompt.wasShown() else {
            markIsMissing = false
            return
        }
        let cache = dependencies.boardGamesCache
        var marks = await cache.document(ownerUserID: userID).marks
        if marks == nil, fetching {
            _ = try? await cache.fetchMarks(from: dependencies.boardGamesGateway, ownerUserID: userID)
            marks = await cache.document(ownerUserID: userID).marks
        }
        guard currentUserID == userID else { return }
        markIsMissing = marks.map { $0.mine == nil } ?? false
    }

    private func markEditor(savedMark: RemoteBoardGameMark?, userID: UUID) -> BoardMarkEditorModel {
        .live(
            savedMark: savedMark,
            initial: BoardPieceStyle.initial(of: participants.currentName),
            userID: userID,
            dependencies: dependencies
        )
    }

    /// Follows writes to the Games cache and the pending operations. The change
    /// carries no rows, so a send queued for chat or a memory reloads too. The
    /// reload skips unchanged values, and a burst of writes while one reload runs
    /// makes one more reload.
    func observeStoreChanges() async {
        let (dirty, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let forwarder = Task {
            for await change in LocalStoreChanges.changes(in: .games, .pendingOperations) {
                if change.ownerUserID == nil || change.ownerUserID == currentUserID {
                    signal.yield()
                }
            }
            signal.finish()
        }
        defer { forwarder.cancel() }
        for await _ in dirty {
            guard !Task.isCancelled else { return }
            await reload()
        }
    }
}

extension GamesViewModel {
    func chatPreview(for kind: GameKind) async -> GameChatPreview? {
        guard let userID = participants.currentUserID else { return nil }
        let preview = await GameChatPreviewLoader(dependencies: dependencies).load(for: kind, userID: userID)
        guard participants.currentUserID == userID, !Task.isCancelled else { return nil }
        return preview
    }

    /// What the kind's hub tile shows in place of its objects.
    func tilePicture(for kind: GameKind) async -> GameHubTilePicture? {
        guard let userID = currentUserID, let preview = await chatPreview(for: kind) else { return nil }
        return GameHubTilePicture(
            preview: preview, drawings: historyDrawings, ownerUserID: userID, participants: participants)
    }
}
