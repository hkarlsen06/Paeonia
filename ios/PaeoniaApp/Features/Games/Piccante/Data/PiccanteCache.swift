import Foundation

nonisolated struct PiccanteShownPosition: Codable, Equatable, Sendable {
    var number: Int
    var bites: Int
}
nonisolated struct PiccanteDocument: GamesPersistedDocument {
    var state: RemotePiccanteState?
    var shown: PiccanteShownPosition?
    var lastFinished: RemotePiccanteGame?
    var refusedMoves: [PiccanteMove] = []
    var refused = false
    var refusals: [UUID] = []
}
protocol PiccanteCaching: Actor {
    func document(ownerUserID: UUID) -> PiccanteDocument
    /// The live feed's write, or the answer to a move. It wins over every
    /// one-shot read that started before it, unless it is older than the kept state.
    func saveState(_ state: RemotePiccanteState, ownerUserID: UUID)
    /// Takes a ticket for a one-shot read that is about to start.
    func beginFetch() -> Int
    /// Saves a one-shot read, unless a live write, a purge, or a read that
    /// started later was saved after `ticket` was taken. A read that is newer
    /// than the kept state is saved anyway. Returns whether it saved.
    @discardableResult
    func saveFetchedState(_ state: RemotePiccanteState, ownerUserID: UUID, ticket: Int) -> Bool
    func saveShown(_ shown: PiccanteShownPosition, ownerUserID: UUID)
    func recordRefusal(operationID: UUID, ownerUserID: UUID) -> Int
    func refuse(_ move: PiccanteMove, ownerUserID: UUID)
    func takeRefused(ownerUserID: UUID) -> [PiccanteMove]
}
extension PiccanteCaching {
    /// Reads the server's state once and caches it, unless the live feed cached
    /// something newer while the request ran. Returns false when the answer is
    /// for another person, which is not cached.
    nonisolated func fetchState(from gateway: any PiccanteGateway, ownerUserID: UUID) async throws -> Bool {
        let ticket = await beginFetch()
        let loaded = try await gateway.loadPiccante()
        guard loaded.userID == ownerUserID else { return false }
        await saveFetchedState(loaded, ownerUserID: ownerUserID, ticket: ticket)
        return true
    }
}
nonisolated extension PiccanteDocument {
    /// Takes a state from the server unless it is older than the one kept.
    mutating func accept(_ newState: RemotePiccanteState) -> Bool {
        if let state, newState.isOlder(than: state) { return false }
        state = newState
        if let result = newState.unseenResult { lastFinished = result }
        if let game = newState.game, game.phase == .finished { lastFinished = game }
        return true
    }
}
actor PiccanteCache: PiccanteCaching {
    static let shared = PiccanteCache()
    private var store: GamesDocumentStore<PiccanteDocument>
    private var order = GamesStateWriteOrder()
    init(directoryURL: URL = GamesDocumentStore<PiccanteDocument>.defaultDirectoryURL(named: "PiccanteCache")) {
        store = GamesDocumentStore(directoryURL: directoryURL, schemaVersion: 1)
    }
    func document(ownerUserID: UUID) -> PiccanteDocument { store.document(ownerUserID: ownerUserID) }
    func saveState(_ state: RemotePiccanteState, ownerUserID: UUID) {
        guard state.userID == ownerUserID else { return }
        var kept = document(ownerUserID: ownerUserID)
        guard kept.accept(state) else { return }
        order.overrideFetches()
        store.save(kept, ownerUserID: ownerUserID)
    }
    func beginFetch() -> Int { order.ticket() }
    func saveFetchedState(_ state: RemotePiccanteState, ownerUserID: UUID, ticket: Int) -> Bool {
        guard state.userID == ownerUserID else { return false }
        var kept = document(ownerUserID: ownerUserID)
        let isNewer = kept.state.map { $0.isOlder(than: state) } ?? false
        guard kept.accept(state), order.acceptFetch(ticket) || isNewer else { return false }
        store.save(kept, ownerUserID: ownerUserID)
        return true
    }
    func saveShown(_ shown: PiccanteShownPosition, ownerUserID: UUID) {
        store.update(ownerUserID: ownerUserID) { $0.shown = shown }
    }
    func recordRefusal(operationID: UUID, ownerUserID: UUID) -> Int {
        store.update(ownerUserID: ownerUserID) {
            $0.refusals.append(operationID)
            $0.refusals = Array($0.refusals.suffix(100))
            return $0.refusals.count { $0 == operationID }
        }
    }
    func refuse(_ move: PiccanteMove, ownerUserID: UUID) {
        store.update(ownerUserID: ownerUserID) { $0.refusedMoves.append(move) }
    }
    func takeRefused(ownerUserID: UUID) -> [PiccanteMove] {
        store.update(ownerUserID: ownerUserID) {
            let moves = $0.refusedMoves
            $0.refusedMoves = []
            return moves
        }
    }
    func clearAll() {
        order.overrideFetches()
        store.clear()
    }
}

nonisolated struct PiccanteLiveFeed: LiveFeed {
    var activation: LiveFeedActivation { .gameState(.piccante) }
    let cache: any PiccanteCaching
    func run(session: SyncSession, live: LiveQueryService) async {
        guard session.activeCoupleID != nil else { return }
        for await result in live.subscribe("piccante:get_piccante", as: RemotePiccanteState.self) {
            guard !Task.isCancelled else { return }
            guard case .value(let state) = result else { continue }
            await cache.saveState(state, ownerUserID: session.userID)
            guard !Task.isCancelled else { return }
            LocalStoreChanges.post(.games, ownerUserID: session.userID)
        }
    }
}

actor InMemoryPiccanteCache: PiccanteCaching {
    private var documents: [UUID: PiccanteDocument] = [:]
    private var order = GamesStateWriteOrder()
    init(state: RemotePiccanteState? = nil) {
        if let state {
            documents[state.userID] = PiccanteDocument(
                state: state, lastFinished: state.unseenResult ?? (state.game?.phase == .finished ? state.game : nil))
        }
    }
    func document(ownerUserID: UUID) -> PiccanteDocument { documents[ownerUserID] ?? PiccanteDocument() }
    func saveState(_ state: RemotePiccanteState, ownerUserID: UUID) {
        guard state.userID == ownerUserID, documents[ownerUserID, default: PiccanteDocument()].accept(state)
        else { return }
        order.overrideFetches()
    }
    func beginFetch() -> Int { order.ticket() }
    func saveFetchedState(_ state: RemotePiccanteState, ownerUserID: UUID, ticket: Int) -> Bool {
        guard state.userID == ownerUserID else { return false }
        var document = documents[ownerUserID, default: PiccanteDocument()]
        let isNewer = document.state.map { $0.isOlder(than: state) } ?? false
        guard document.accept(state), order.acceptFetch(ticket) || isNewer else { return false }
        documents[ownerUserID] = document
        return true
    }
    func saveShown(_ shown: PiccanteShownPosition, ownerUserID: UUID) {
        documents[ownerUserID, default: PiccanteDocument()].shown = shown
    }
    func recordRefusal(operationID: UUID, ownerUserID: UUID) -> Int {
        documents[ownerUserID, default: PiccanteDocument()].refusals.append(operationID)
        return documents[ownerUserID]?.refusals.count { $0 == operationID } ?? 0
    }
    func refuse(_ move: PiccanteMove, ownerUserID: UUID) {
        documents[ownerUserID, default: PiccanteDocument()].refusedMoves.append(move)
    }
    func takeRefused(ownerUserID: UUID) -> [PiccanteMove] {
        let moves = documents[ownerUserID]?.refusedMoves ?? []
        documents[ownerUserID]?.refusedMoves = []
        return moves
    }
}
