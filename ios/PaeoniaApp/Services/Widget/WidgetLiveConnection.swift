import Foundation

/// Where and how to reach the live drawing relay, from `widget:create_widget_live_ticket`.
nonisolated struct WidgetLiveTicket: Decodable, Sendable {
    let url: URL
    let ticket: String
}

/// Keeps one socket open to the live drawing relay while the canvas is on
/// screen. After a drop it waits (1 s doubling to 30 s, scaled by a random 0.5 to 1)
/// and connects again with a fresh ticket, so Convex checks access on every connect.
/// Every frame this phone sends is sealed for the partner (`LiveFrameSeal`), and only the partner's
/// sealed frames and the relay's own `welcome`, `joined` and `left` are taken. A call's frames come
/// sealed by `CallSignalSeal` and pass as they are, in the call's room only.
/// Not final, so the two-phone simulation tests can stand in a fake relay for the socket.
class WidgetLiveConnection {
    typealias TicketProvider = @Sendable (UUID) async throws -> WidgetLiveTicket?

    nonisolated static let defaultTicketProvider: TicketProvider = { coupleID in
        let client = try PaeoniaConvexClientProvider.shared.client()
        return try await client.mutation(
            "widget:create_widget_live_ticket",
            args: ["p_couple_id": coupleID.uuidString]
        )
    }

    /// How the connection notices that it is gone.
    nonisolated enum KeepAlive: Sendable {
        /// A WebSocket ping every 15 seconds, because proxies close a socket that has been quiet for
        /// about 100 seconds.
        case standard
        /// The text `ping` every 5 seconds, which the relay's presence room answers with `pong` without
        /// waking. The room closes a socket that stops pinging, and this side drops one that hears
        /// nothing for 15 seconds, so both phones learn of a lost connection within seconds.
        case presence
        /// The text `ping` about as often as the call's stats, so `roundTrip` stays fresh. The call keeps its socket
        /// while a ping waits, because a weak network holds the pong behind the call's video.
        case call

        var interval: Duration {
            switch self {
            case .standard: .seconds(15)
            case .presence: .seconds(5)
            case .call: .seconds(2)
            }
        }

        /// How long the socket may go without hearing anything before this side drops it.
        var silenceLimit: Duration? {
            switch self {
            case .standard, .call: nil
            case .presence: .seconds(15)
            }
        }
    }
    /// A socket that stayed open this long was a working connection, so the next
    /// drop waits only the shortest time again. A socket that keeps closing right
    /// after it opens keeps backing off, because each connect costs a Convex call.
    private static let stableConnection: Duration = .seconds(10)

    var onMessage: ((WidgetLiveMessage) -> Void)?
    /// A call setup message, as the JSON of a `CallSealedEnvelope`. `CallRelay` decodes it.
    var onCallData: ((Data) -> Void)?
    /// A presence message, as the JSON of a `PresenceRelayMessage`.
    var onPresenceData: ((Data) -> Void)?
    /// The socket closed. Not called after `stop()`.
    var onDisconnect: (() -> Void)?
    /// The server gave no ticket or refused one for good (`endsTrying`), so the connection stopped
    /// trying. The next `start()` tries again, such as when the screen comes back.
    var onUnavailable: (() -> Void)?

    private let coupleID: UUID
    private let room: LiveRelayRoom
    private let encryption: PaeoniaEncryption
    /// Takes the slot of each frame this phone sends, and checks the partner's for a replay.
    private var frameSeal: LiveFrameSeal
    /// Seals and sends the frames off the main actor, in the order of their slots.
    private let outbox: LiveFrameOutbox
    private let ticketProvider: TicketProvider
    private var initialTicket: WidgetLiveTicket?
    private let session: URLSession
    /// The longest wait between reconnects. A call keeps it short.
    private let backoff: LiveBackoff
    private let keepAlive: KeepAlive
    /// When the socket last heard anything, for `KeepAlive.silenceLimit`.
    private var lastHeard = ContinuousClock.now
    /// When each text `ping` this socket has not heard answered yet went out, oldest first. The relay answers them in
    /// order.
    private var pingsOut: [ContinuousClock.Instant] = []
    /// The newest answer's round trip, kept across sockets, because a call's socket connects again when its connection
    /// does: between the phones the answering one had none from 5 s after the answer, just as its video paused.
    private var lastPingRoundTrip: Duration?
    private var runTask: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private let decoder = JSONDecoder()
    /// Each game's handler of its own messages, keyed by the `game` tag of the
    /// envelope. One room can carry several message types, such as a board
    /// game's moves and Ludo's rolls. `GameLiveChannel` registers them.
    private var gameHandlers: [String: (Data) -> Void] = [:]

    init(
        coupleID: UUID,
        ticketProvider: @escaping TicketProvider = defaultTicketProvider,
        initialTicket: WidgetLiveTicket? = nil,
        session: URLSession = .paeonia,
        maxBackoff: Duration = .seconds(30),
        keepAlive: KeepAlive = .standard,
        room: LiveRelayRoom = .canvas,
        encryption: PaeoniaEncryption = .shared
    ) {
        self.coupleID = coupleID
        self.room = room
        self.encryption = encryption
        frameSeal = LiveFrameSeal(room: room, encryption: encryption)
        outbox = LiveFrameOutbox(room: room.object)
        self.ticketProvider = ticketProvider
        self.initialTicket = initialTicket
        self.session = session
        self.keepAlive = keepAlive
        backoff = LiveBackoff(base: .seconds(1), cap: maxBackoff)
    }

    /// How long a text `ping` takes to the relay and back: the newest answer's, or longer while an older ping waits.
    /// Nil until a socket had an answer.
    var roundTrip: Duration? {
        guard let lastPingRoundTrip else { return nil }
        return max(lastPingRoundTrip, pingsOut.first.map { ContinuousClock.now - $0 } ?? .zero)
    }

    func start() {
        guard runTask == nil else {
            return
        }
        runTask = Task { [weak self] in
            await self?.run()
        }
    }

    func stop() {
        runTask?.cancel()
        runTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    /// Drops the socket and connects again now, without waiting out a backoff.
    func reconnectNow() {
        stop()
        start()
    }

    /// Sends when connected. A message sent while offline is dropped: the next
    /// connect sends the whole drawing again.
    func send(_ message: WidgetLiveMessage) {
        // A whole canvas takes milliseconds to encode, so the outbox encodes it too.
        send(sealing: { try JSONEncoder().encode(message) })
    }

    /// Sends a game's own message, the JSON of a `GameLiveEnvelope`. Dropped
    /// while offline, like `send(_:)`.
    func send(gameData: Data) {
        send(sealing: { gameData })
    }

    /// Takes the messages whose envelope names `game`, replacing the handler
    /// that took them before.
    func setGameHandler(for game: String, _ handler: @escaping (Data) -> Void) {
        gameHandlers[game] = handler
    }

    func removeGameHandler(for game: String) {
        gameHandlers[game] = nil
    }

    /// Hands a game message, the JSON of a `GameLiveEnvelope`, to the handler of
    /// the game it names. A message no handler takes is dropped.
    func receive(gameData data: Data) {
        guard let tag = try? decoder.decode(GameLiveEnvelopeTag.self, from: data) else {
            return
        }
        gameHandlers[tag.game]?(data)
    }

    /// Sends a call setup message, the JSON of a `CallSealedEnvelope` that `seal` makes off the main actor,
    /// in order with the call's other messages. Dropped while offline. Only the call's room carries it, because
    /// `CallSignalSeal` seals it.
    func send(callSealing seal: @escaping @Sendable () throws -> Data) {
        guard room == .call, let socket else {
            return
        }
        outbox.send(on: socket) { try Self.text(seal()) }
    }

    /// Sends a presence message, the JSON of a `PresenceRelayMessage`. Dropped while offline.
    func send(presenceData: Data) {
        send(sealing: { presenceData })
    }

    /// Seals a drawing, game or presence frame and sends it, after every frame sent before it. A phone without
    /// verified keys sends nothing.
    private func send(sealing frame: @escaping @Sendable () throws -> Data) {
        guard room != .call, let socket else {
            return
        }
        let slot = frameSeal.nextSlot()
        outbox.send(on: socket) { [encryption] in
            try LiveFrameSeal.seal(Self.text(frame()), in: slot, encryption: encryption)
        }
    }

    private nonisolated static func text(_ data: Data) throws -> String {
        guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.coderInvalidValue) }
        return text
    }
}

extension WidgetLiveConnection {
    /// The next ticket. Nil when none will come: the server has no relay, or it refused this person
    /// for good (`endsTrying`). Throws an error worth another try.
    private func nextTicket() async throws -> WidgetLiveTicket? {
        if let initialTicket {
            self.initialTicket = nil
            return initialTicket
        }
        do {
            return try await ticketProvider(coupleID)
        } catch let error where Self.endsTrying(error) {
            // Signed out or refused: asking again would fail the same way for good.
            return nil
        }
    }

    private func run() async {
        var attempt = 0
        func waitBeforeRetry() async {
            // Phones that dropped together do not all connect again at once,
            // and a network reconnect wakes this wait right away.
            let delay = backoff.delay(forAttempt: attempt) * Double.random(in: 0.5...1)
            let woke = await Self.sleepOrReconnect(for: delay)
            attempt = woke ? 0 : attempt + 1
        }
        while !Task.isCancelled {
            let ticket: WidgetLiveTicket?
            do {
                ticket = try await nextTicket()
            } catch {
                await waitBeforeRetry()
                continue
            }
            // No relay is set up on the server, or this person can't have a ticket now. Drawing works as before.
            guard let ticket, !Task.isCancelled else {
                if !Task.isCancelled { stopTrying() }
                return
            }

            let socket = openSocket(with: ticket)
            lastHeard = .now
            let pinger = startKeepAlive(on: socket)
            let openedAt = ContinuousClock.now
            await receiveUntilClosed(socket)
            let isCleanSessionRollover = socket.closeCode.rawValue == 4_001
            if isCleanSessionRollover || ContinuousClock.now - openedAt >= Self.stableConnection {
                attempt = 0
            }
            pinger.cancel()
            // A closed socket's pings go unanswered, which would read as a growing round trip.
            pingsOut = []
            socket.cancel(with: .goingAway, reason: nil)
            guard !Task.isCancelled else {
                return
            }
            self.socket = nil
            onDisconnect?()
            // Reconnect immediately on the relay's 10-minute session rollover (`4001`) instead of
            // sleeping through a backoff window during an active call.
            if !isCleanSessionRollover {
                await waitBeforeRetry()
            }
        }
    }

    /// A refusal can pass, such as keys that were changing, so a later `start()` asks again.
    private func stopTrying() {
        runTask = nil
        onUnavailable?()
    }

    /// Whether a ticket error means this person can't have a ticket now: signed out, no access to
    /// the room, or keys that are locked or revoked. A network or rate-limit error is worth another try.
    nonisolated static func endsTrying(_ error: any Error) -> Bool {
        switch error {
        case let error as PaeoniaConvexError:
            switch error {
            case .notAuthenticated, .http(status: 401, _), .http(status: 403, _),
                 .server(code: PaeoniaConvexError.accessDeniedCode?, message: _):
                return true
            case .server, .http:
                return false
            }
        case let error as ContentProtectionError:
            return error == .locked || error == .revoked
        default:
            return false
        }
    }

    private nonisolated static func sleepOrReconnect(for duration: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                try? await Task.sleep(for: duration)
                return false
            }
            group.addTask {
                for await _ in NetworkReconnectSignal.shared.reconnects() {
                    return true
                }
                try? await Task.sleep(for: .seconds(86_400))
                return false
            }
            let woke = await group.next() ?? false
            group.cancelAll()
            return woke
        }
    }

    private func startKeepAlive(on socket: URLSessionWebSocketTask) -> Task<Void, Never> {
        let keepAlive = keepAlive
        return Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: keepAlive.interval)
                guard !Task.isCancelled else { return }
                if let limit = keepAlive.silenceLimit, let self, ContinuousClock.now - lastHeard > limit {
                    socket.cancel(with: .goingAway, reason: nil)
                    return
                }
                // A failed ping means the connection is gone even if receive has not noticed.
                // Cancelling makes receive return, so the loop reconnects.
                switch keepAlive {
                case .standard:
                    let pingTimer = Task {
                        try? await Task.sleep(for: .seconds(8))
                        guard !Task.isCancelled else { return }
                        socket.cancel(with: .goingAway, reason: nil)
                    }
                    socket.sendPing { error in
                        pingTimer.cancel()
                        if error != nil { socket.cancel(with: .goingAway, reason: nil) }
                    }
                case .presence, .call:
                    self?.pingsOut.append(.now)
                    socket.send(.string("ping")) { error in
                        if error != nil { socket.cancel(with: .goingAway, reason: nil) }
                    }
                }
            }
        }
    }

    private func openSocket(with ticket: WidgetLiveTicket) -> URLSessionWebSocketTask {
        var request = URLRequest(url: ticket.url)
        request.setValue("Bearer \(ticket.ticket)", forHTTPHeaderField: "Authorization")
        let socket = session.webSocketTask(with: request)
        // A full drawing sent to someone who joins can be larger than the
        // 1 MB default. Sealed, it stays within the relay's `MAX_MESSAGE_BYTES`.
        socket.maximumMessageSize = LiveFrameSeal.maxSealedBytes
        self.socket = socket
        socket.resume()
        return socket
    }

    /// Hands each message to `onMessage` until the socket closes, by either
    /// side or by the network.
    private func receiveUntilClosed(_ socket: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            guard let message = try? await socket.receive() else {
                break
            }
            lastHeard = .now
            if case .string("pong") = message, !pingsOut.isEmpty {
                lastPingRoundTrip = .now - pingsOut.removeFirst()
            }
            guard case let .string(text) = message, text != "pong" else {
                continue
            }
            // Opening and parsing wait for each message in turn, so they keep their order.
            let received = await Self.receive(text, room: room, encryption: encryption)
            guard !Task.isCancelled else {
                break
            }
            if let received { deliver(received) }
        }
    }

    private func deliver(_ received: Received) {
        if let opened = received.opened, (try? frameSeal.admit(opened)) == nil { return }
        switch received.incoming {
        case let .game(data):
            receive(gameData: data)
        case let .call(data):
            onCallData?(data)
        case let .presence(data):
            onPresenceData?(data)
        case let .live(decoded):
            onMessage?(decoded)
        }
    }

    /// What one relay message holds, parsed off the main actor.
    nonisolated enum Incoming: Sendable {
        case game(Data)
        case call(Data)
        case presence(Data)
        case live(WidgetLiveMessage)
    }

    /// A relay message and, when the partner sealed it, what `LiveFrameSeal.admit` checks for a replay.
    nonisolated struct Received: Sendable {
        let incoming: Incoming
        let opened: LiveFrameSeal.Opened?
    }

    /// Opens a sealed frame and parses what it holds. Plaintext passes only as the relay's own `welcome`,
    /// `joined` and `left`, rebuilt from their relay fields, or as a call frame in the call's room, which
    /// `CallRelay` opens. Anything else readable is dropped, as is a sealed frame that claims to be the relay.
    @concurrent
    static func receive(_ text: String, room: LiveRelayRoom, encryption: PaeoniaEncryption) async -> Received? {
        if text.hasPrefix("p1.") {
            guard room != .call,
                  let opened = try? LiveFrameSeal.open(text, room: room, encryption: encryption),
                  let incoming = await parse(opened.frame), incoming.isPartnerFrame
            else { return nil }
            return Received(incoming: incoming, opened: opened)
        }
        switch await parse(text) {
        case let .call(data):
            return room == .call ? Received(incoming: .call(data), opened: nil) : nil
        case let .live(message) where message.type.isFromRelay:
            let control = WidgetLiveMessage(
                type: message.type, id: message.id, peers: message.peers, reason: message.reason
            )
            return Received(incoming: .live(control), opened: nil)
        case .live, .game, .presence, nil:
            return nil
        }
    }

    /// Decodes a message once. A game or call message keeps its JSON for its channel. A
    /// drawing message also gets its strokes decoded, which can take long for a
    /// whole-canvas snapshot.
    @concurrent
    static func parse(_ text: String) async -> Incoming? {
        let data = Data(text.utf8)
        switch try? JSONDecoder().decode(IncomingWrapper.self, from: data) {
        case .game:
            return .game(data)
        case .call:
            return .call(data)
        case .presence:
            return .presence(data)
        case var .live(message):
            message.preparedUpserts = message.decodeUpserts()
            return message.isWithinLimits ? .live(message) : nil
        case nil:
            return nil
        }
    }
}

nonisolated extension WidgetLiveConnection.Incoming {
    /// What the partner may send inside a sealed frame: never a call frame, which has its own seal, nor a
    /// message only the relay sends.
    var isPartnerFrame: Bool {
        switch self {
        case .game, .presence: true
        case .call: false
        case let .live(message): !message.type.isFromRelay
        }
    }
}

nonisolated extension WidgetLiveMessage.Kind {
    /// `welcome`, `joined` and `left` come from the relay, never from the partner.
    var isFromRelay: Bool {
        switch self {
        case .welcome, .joined, .left: true
        case .live, .liveEnd, .ops, .hello: false
        }
    }
}

/// Tells a game, call or presence message from a drawing message in the same parse that decodes it.
private nonisolated enum IncomingWrapper: Decodable {
    case game
    case call
    case presence
    case live(WidgetLiveMessage)

    private enum PresenceKey: String, CodingKey { case presence }

    init(from decoder: any Decoder) throws {
        if (try? GameLiveEnvelopeTag(from: decoder)) != nil {
            self = .game
        } else if (try? CallLiveEnvelopeTag(from: decoder)) != nil {
            self = .call
        } else if (try? decoder.container(keyedBy: PresenceKey.self))?.contains(.presence) == true {
            self = .presence
        } else {
            self = try .live(WidgetLiveMessage(from: decoder))
        }
    }
}
