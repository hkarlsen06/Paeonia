import Foundation
@testable import PaeoniaApp

/// One phone's connection to the fake server, with the faults the driver turns on.
///
/// Every call yields first, so it is asynchronous like a real request. Offline,
/// it fails as `URLSession` does. Otherwise the fault plan may drop it before
/// the server sees it, drop the answer after the server applied it, refuse it
/// with a bare "Server Error", or hold it until the driver lets it go. A call
/// that is still on its way when the app is force quit never answers that app.
@MainActor
final class SimNetwork {
    enum Fault: String {
        case none
        case dropBefore
        case dropAfter
        case serverError
        case hold
    }

    /// How a held call ends when the driver lets it go.
    enum Release {
        case deliver
        case dropBefore
        case dropAfter
    }

    private final class HeldCall {
        let name: String
        let number: Int
        var continuation: CheckedContinuation<Release, Never>?

        init(name: String, number: Int) {
            self.name = name
            self.number = number
        }
    }

    let name: String
    private let log: SimLog
    private var random: SimRandom
    /// Set to draw each call's fault from its name and number, so one call more or less
    /// does not move every later fault to another call.
    private let faultSeed: UInt64?
    private var callNumbers: [String: Int] = [:]
    var isOnline = true
    /// Faults are drawn only while this is on. The driver turns it off to settle.
    var faultsEnabled = true
    var dropRate = 0.04
    var serverErrorRate = 0.01
    var holdRate = 0.04
    /// Bumped by a force quit. A call started by an older app never answers.
    private(set) var incarnation = 0
    private var held: [HeldCall] = []
    /// Calls between their start and their answer, held ones included.
    private(set) var inFlight = 0
    private(set) var callCount = 0

    init(name: String, log: SimLog, random: SimRandom, faultSeed: UInt64? = nil) {
        self.name = name
        self.log = log
        self.random = random
        self.faultSeed = faultSeed
    }

    var heldCount: Int {
        held.count
    }

    func killApp() {
        incarnation += 1
    }

    /// Lets the oldest held calls go, each with an ending drawn from the plan.
    func releaseHeld(count: Int? = nil, deliverAll: Bool = false) {
        let releasing = Array(held.prefix(count ?? held.count))
        held.removeFirst(releasing.count)
        for call in releasing {
            let plan: [(Release, Double)] = [(.deliver, 6), (.dropBefore, 1), (.dropAfter, 1)]
            let release: Release = deliverAll ? .deliver : draw(plan, for: "release \(call.name)", number: call.number)
            log.add("\(name) net release \(call.name) \(release)")
            call.continuation?.resume(returning: release)
        }
    }

    private var scriptedFaults: [String: [Fault]] = [:]

    /// The next call named `callName` gets `fault`, whatever the plan says.
    func failNext(_ callName: String, with fault: Fault) {
        scriptedFaults[callName, default: []].append(fault)
    }

    private func draw<T>(_ plan: [(T, Double)], for key: String, number: Int) -> T {
        guard let faultSeed else { return random.weighted(plan) }
        // FNV-1a, because Swift's own hashes differ between processes.
        let offset: UInt64 = 0xCBF2_9CE4_8422_2325
        let hash = "\(key) \(number)".utf8.reduce(offset) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
        var own = SimRandom(seed: faultSeed ^ hash)
        return own.weighted(plan)
    }

    private func drawFault(for callName: String, number: Int) -> Fault {
        if var scripted = scriptedFaults[callName], !scripted.isEmpty {
            let fault = scripted.removeFirst()
            scriptedFaults[callName] = scripted
            return fault
        }
        guard faultsEnabled else { return .none }
        // Presence is a fire-and-forget heartbeat. Holding it would only delay
        // the next one, so it only drops.
        let canHold = callName != "presence"
        let plan: [(Fault, Double)] = [
            (.none, 1 - dropRate * 2 - serverErrorRate - (canHold ? holdRate : 0)),
            (.dropBefore, dropRate),
            (.dropAfter, dropRate),
            (.serverError, serverErrorRate),
            (.hold, canHold ? holdRate : 0),
        ]
        return draw(plan, for: callName, number: number)
    }

    /// - Parameter started: The incarnation of the app that makes the call.
    func call<T>(_ callName: String, from started: Int, apply: () throws -> T) async throws -> T {
        try requireCurrent(started)
        callCount += 1
        let number = callNumbers[callName, default: 0] + 1
        callNumbers[callName] = number
        inFlight += 1
        defer { inFlight -= 1 }
        await Task.yield()
        guard isOnline else { throw URLError(.notConnectedToInternet) }
        var fault = drawFault(for: callName, number: number)
        if fault == .hold {
            fault = await holdUntilReleased(callName, number: number)
            guard isOnline || fault == .dropAfter else { throw URLError(.networkConnectionLost) }
        }
        try failBeforeServer(fault, callName)
        let result = try applyOnServer(callName, apply: apply)
        if fault == .dropAfter {
            log.add("\(name) net dropAfter \(callName)")
            throw URLError(.networkConnectionLost)
        }
        // The app that sent it is gone, so nobody reads the answer.
        try requireCurrent(started)
        return result
    }

    private func requireCurrent(_ started: Int) throws {
        guard started == incarnation else { throw CancellationError() }
    }

    /// Parks the call until the driver lets it go, then returns how it ends.
    private func holdUntilReleased(_ callName: String, number: Int) async -> Fault {
        log.add("\(name) net hold \(callName)")
        let call = HeldCall(name: callName, number: number)
        let release = await withCheckedContinuation { continuation in
            call.continuation = continuation
            held.append(call)
        }
        switch release {
        case .deliver: return .none
        case .dropBefore: return .dropBefore
        case .dropAfter: return .dropAfter
        }
    }

    private func failBeforeServer(_ fault: Fault, _ callName: String) throws {
        switch fault {
        case .dropBefore:
            log.add("\(name) net dropBefore \(callName)")
            throw URLError(.networkConnectionLost)
        case .serverError:
            log.add("\(name) net serverError \(callName)")
            throw PaeoniaConvexError.server(code: nil, message: "[Request ID: sim] Server Error")
        case .none, .dropAfter, .hold:
            break
        }
    }

    private func applyOnServer<T>(_ callName: String, apply: () throws -> T) throws -> T {
        let result: T
        do {
            result = try apply()
        } catch {
            log.add("\(name) \(callName) refused: \(error)")
            throw error
        }
        let writes = [
            "pick", "submitDrawing", "reopen", "guess", "giveUp", "reaction",
            "resultSeen", "upload", "submitPart", "revealSeen", "star",
        ]
        if writes.contains(callName) {
            log.add("\(name) \(callName) applied")
        }
        return result
    }
}

/// `DrawAndGuessGateway` for one person, through their phone's network.
final class SimGateway: DrawAndGuessGateway, @unchecked Sendable {
    private let user: UUID
    private let server: SimServer
    private let network: SimNetwork
    private let incarnation: Int

    @MainActor
    init(user: UUID, server: SimServer, network: SimNetwork) {
        self.user = user
        self.server = server
        self.network = network
        incarnation = network.incarnation
    }

    @MainActor
    private func call<T>(_ name: String, _ apply: @MainActor (SimServer, UUID) throws -> T) async throws -> T {
        try await network.call(name, from: incarnation) { try apply(server, user) }
    }

    func setSettings(playStyle: GamePlayStyle, language: GameLanguage) async throws -> RemoteGameSettings {
        try await call("setSettings") { $0.setSettings(user: $1, playStyle: playStyle, language: language) }
    }

    func markSettingsSeen() async throws -> RemoteGameSettings {
        try await call("markSettingsSeen") { server, _ in try server.markSettingsSeen() }
    }

    func ensureDrawAndGuessGame() async throws -> RemoteEnsureGameResult {
        try await call("ensure") { try $0.ensureGame(user: $1) }
    }

    func loadDrawAndGuess() async throws -> RemoteDrawAndGuessState {
        try await call("load") { $0.view(for: $1) }
    }

    func pickWord(_ pick: GamePickWordPayload, operation: SyncClientOperation) async throws -> RemotePickedWord {
        try await call("pick") { try $0.pickWord(user: $1, pick, operation: operation) }
    }

    func submitDrawing(
        roundID: UUID,
        mediaAssetID: UUID,
        operation: SyncClientOperation
    ) async throws -> RemoteSubmitDrawingResult {
        try await call("submitDrawing") {
            try $0.submitDrawing(user: $1, roundID: roundID, assetID: mediaAssetID, operation: operation)
        }
    }

    func markRoundSeen(roundID: UUID) async throws -> RemoteMarkSeenResult {
        try await call("markSeen") { try $0.markSeen(user: $1, roundID: roundID) }
    }

    func submitGuess( // swiftlint:disable:this function_parameter_count
        roundID: UUID,
        guess: String,
        speedBonus: Int?,
        solveMs: Int?,
        hintsUsed: Int?,
        operation: SyncClientOperation
    ) async throws -> RemoteGuessResult {
        try await call("guess") {
            try $0.submitGuess(
                user: $1,
                roundID: roundID,
                guess: guess,
                speedBonus: speedBonus,
                solveMs: solveMs,
                hintsUsed: hintsUsed,
                operation: operation
            )
        }
    }

    func giveUp(roundID: UUID, operation: SyncClientOperation) async throws -> RemoteRoundStateResult {
        try await call("giveUp") { try $0.giveUp(user: $1, roundID: roundID, operation: operation) }
    }

    func reopenDrawing(roundID: UUID, operation: SyncClientOperation) async throws -> RemoteRoundStateResult {
        try await call("reopen") { try $0.reopenDrawing(user: $1, roundID: roundID, operation: operation) }
    }

    func markRoundResultSeen(roundID: UUID) async throws -> RemoteResultSeenResult {
        try await call("resultSeen") { try $0.markResultSeen(user: $1, roundID: roundID) }
    }

    func loadOverview() async throws -> RemoteGamesOverview {
        try await call("overview") { RemoteGamesOverview(drawAndGuess: $0.view(for: $1)) }
    }

    func sendInvite(_: GameKind) async throws -> RemoteInviteResult {
        try await call("invite") { try $0.sendInvite(user: $1) }
    }

    func hideWaitingGame(_: GameKind) throws {
        throw URLError(.unsupportedURL)
    }

    /// The relay ticket. It changes nothing on the server.
    func fetchLiveTicket() async throws {
        try await call("ticket") { _, _ in () }
    }

    func setPresence(_: GameKind, isPresent: Bool) async throws {
        try await call("presence") { $0.setPresence(user: $1, present: isPresent) }
    }

    // The simulation plays rounds. "Our drawings" has its own tests, so these stay offline.

    func loadDrawAndGuessHistory(
        starredOnly _: Bool,
        beforeRoundNumber _: Int?,
        limit _: Int
    ) throws -> RemoteDrawAndGuessHistoryPage {
        throw URLError(.notConnectedToInternet)
    }

    func loadDrawAndGuessHistoryRound(roundID _: UUID) throws -> RemoteDrawAndGuessHistoryRound? {
        throw URLError(.notConnectedToInternet)
    }

    func loadDrawAndGuessRecords() throws -> RemoteDrawAndGuessRecords {
        throw URLError(.notConnectedToInternet)
    }

    func liveDrawAndGuessHistory(starredOnly _: Bool, limit _: Int) -> AsyncStream<RemoteDrawAndGuessHistoryPage> {
        AsyncStream { $0.finish() }
    }
}

/// Drawing uploads and downloads through the phone's network.
final class SimDrawingTransfer: GameDrawingTransferring, @unchecked Sendable {
    private let user: UUID
    private let server: SimServer
    private let network: SimNetwork
    private let incarnation: Int

    @MainActor
    init(user: UUID, server: SimServer, network: SimNetwork) {
        self.user = user
        self.server = server
        self.network = network
        incarnation = network.incarnation
    }

    func uploadDrawing(
        _ data: Data,
        parent: GameUploadParent,
        coupleID _: UUID,
        reserveOperation: SyncClientOperation,
        finalizeOperation _: SyncClientOperation
    ) async throws -> UUID {
        try await upload(data, roundID: parent.id, reserveOperation: reserveOperation)
    }

    @MainActor
    private func upload(_ data: Data, roundID: UUID, reserveOperation: SyncClientOperation) async throws -> UUID {
        try await network.call("upload", from: incarnation) {
            try server.uploadDrawing(user: user, data: data, roundID: roundID, reserveOperation: reserveOperation)
        }
    }

    func downloadDrawing(mediaAssetID: UUID, use _: GameDrawingUse) async throws -> Data {
        try await download(mediaAssetID)
    }

    @MainActor
    private func download(_ assetID: UUID) async throws -> Data {
        try await network.call("download", from: incarnation) { try server.download(assetID: assetID) }
    }
}
