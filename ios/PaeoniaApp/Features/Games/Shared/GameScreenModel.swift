import Foundation

/// A game's view model as its screen opens it and as it invites the partner.
/// Each game keeps its own `stop`, because leaving differs between them.
protocol GameScreenModel: AnyObject {
    var kind: GameKind { get }
    var dependencies: GamesDependencies { get }
    var loops: GameScreenLoops { get }
    var tickInterval: Duration { get }
    var currentUserID: UUID? { get }
    var now: Date { get set }
    var isRunning: Bool { get set }
    var isStopped: Bool { get set }
    var isActive: Bool { get set }
    var invite: GameInviteState { get }
    var localInviteSentAt: Date? { get set }
    var notice: GamesNotice? { get set }

    func reload() async
    func refresh() async
    func recompute()
    func startLive()
    /// Updates what the screen says about the partner, and `invite`.
    func updatePartnerStatus()
}

extension GameScreenModel {
    /// The game screen appeared. Reads the cache, follows changes, and tells the
    /// partner this screen is open.
    func start() async {
        guard !isRunning else { return }
        isRunning = true
        isStopped = false
        isActive = true
        await reload()
        // The screen may have gone away, or the app to the background, while the
        // cache was read. Opening presence and sockets now would leave them open.
        guard isRunning, !Task.isCancelled else { return }
        loops.beginObserving(
            currentUserID: { [weak self] in self?.currentUserID },
            reload: { [weak self] in await self?.reload() }
        )
        loops.beginTicking(every: tickInterval) { [weak self] in
            guard let self else { return }
            now = dependencies.now()
            recompute()
        }
        if isActive {
            loops.beginHeartbeat()
            startLive()
        }
        // The live feed keeps the cache current. This read covers a build without
        // it and the first launch, when the cache is empty.
        await refresh()
    }

    /// "Tell [Name] you want to play". One invite every 15 minutes.
    func sendInvite() async {
        // The button may have come back since the last tick.
        now = dependencies.now()
        updatePartnerStatus()
        guard invite == .available else { return }
        localInviteSentAt = dependencies.now()
        recompute()
        let delivery = await GameInviteDelivery.send(kind, through: dependencies.gateway)
        localInviteSentAt = delivery.localSentAt(optimistic: localInviteSentAt)
        if let failure = delivery.failure {
            notice = .couldNotSendInvite(failure)
        }
        recompute()
    }
}
