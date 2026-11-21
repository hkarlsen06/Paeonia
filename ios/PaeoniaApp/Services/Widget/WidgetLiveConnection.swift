import Foundation

/// Where and how to reach the live drawing relay, from `widget:create_widget_live_ticket`.
nonisolated struct WidgetLiveTicket: Decodable, Sendable {
    let url: URL
    let ticket: String
}

/// Keeps one socket open to the live drawing relay while the canvas is on
/// screen. After a drop it waits (1 s doubling to 30 s, scaled by a random 0.5 to 1)
/// and connects again with a fresh ticket, so Convex checks access on every connect.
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

    private static let pingInterval: Duration = .seconds(25)
    /// A socket that stayed open this long was a working connection, so the next
    /// drop waits only the shortest time again. A socket that keeps closing right
    /// after it opens keeps backing off, because each connect costs a Convex call.
    private static let stableConnection: Duration = .seconds(10)

    var onMessage: ((WidgetLiveMessage) -> Void)?
    /// A call setup message, as the JSON of a `CallLiveEnvelope`. `CallRelay` decodes it.
    var onCallData: ((Data) -> Void)?
    /// The socket closed. Not called after `stop()`.
    var onDisconnect: (() -> Void)?

    private let coupleID: UUID
    private let ticketProvider: TicketProvider
    private let session: URLSession
    /// The longest wait between reconnects. A call keeps it short.
    private let backoff: LiveBackoff
    private var runTask: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    /// Each game's handler of its own messages, keyed by the `game` tag of the
    /// envelope. One room can carry several message types, such as a board
    /// game's moves and Ludo's rolls. `GameLiveChannel` registers them.
    private var gameHandlers: [String: (Data) -> Void] = [:]

    init(
        coupleID: UUID,
        ticketProvider: @escaping TicketProvider = defaultTicketProvider,
        session: URLSession = .paeonia,
        maxBackoff: Duration = .seconds(30)
    ) {
        self.coupleID = coupleID
        self.ticketProvider = ticketProvider
        self.session = session
        backoff = LiveBackoff(base: .seconds(1), cap: maxBackoff)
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
        guard let socket,
              let data = try? encoder.encode(message),
              let text = String(data: data, encoding: .utf8)
        else {
            return
        }
        socket.send(.string(text)) { _ in }
    }

    /// Sends a game's own message, the JSON of a `GameLiveEnvelope`. Dropped
    /// while offline, like `send(_:)`.
    func send(gameData: Data) {
        send(text: gameData)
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

    /// Sends a call setup message, the JSON of a `CallLiveEnvelope`. Dropped while offline.
    func send(callData: Data) {
        send(text: callData)
    }

    private func send(text data: Data) {
        guard let socket, let text = String(data: data, encoding: .utf8) else {
            return
        }
        socket.send(.string(text)) { _ in }
    }

    private func run() async {
        var attempt = 0
        func waitBeforeRetry() async {
            // Phones that dropped together do not all connect again at once.
            try? await Task.sleep(for: backoff.delay(forAttempt: attempt) * Double.random(in: 0.5...1))
            attempt += 1
        }
        while !Task.isCancelled {
            let ticket: WidgetLiveTicket?
            do {
                ticket = try await ticketProvider(coupleID)
            } catch {
                await waitBeforeRetry()
                continue
            }
            // No relay is set up on the server. Drawing works as before.
            guard let ticket, !Task.isCancelled else {
                return
            }

            let socket = openSocket(with: ticket)
            // Proxies close a socket that has been quiet for about 100 seconds.
            let pinger = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.pingInterval)
                    // A failed ping means the connection is gone even if receive has not noticed.
                    // Cancelling makes receive return, so the loop reconnects.
                    socket.sendPing { error in
                        if error != nil { socket.cancel(with: .goingAway, reason: nil) }
                    }
                }
            }

            let openedAt = ContinuousClock.now
            await receiveUntilClosed(socket)
            if ContinuousClock.now - openedAt >= Self.stableConnection {
                attempt = 0
            }
            pinger.cancel()
            socket.cancel(with: .goingAway, reason: nil)
            guard !Task.isCancelled else {
                return
            }
            self.socket = nil
            onDisconnect?()
            await waitBeforeRetry()
        }
    }

    private func openSocket(with ticket: WidgetLiveTicket) -> URLSessionWebSocketTask {
        var request = URLRequest(url: ticket.url)
        request.setValue("Bearer \(ticket.ticket)", forHTTPHeaderField: "Authorization")
        let socket = session.webSocketTask(with: request)
        // A full drawing sent to someone who joins can be larger than the
        // 1 MB default. The relay forwards up to 3 MB (`MAX_MESSAGE_BYTES`).
        socket.maximumMessageSize = 3 * 1_048_576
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
            guard case let .string(text) = message else {
                continue
            }
            // Parsing waits for each message in turn, so they keep their order.
            let incoming = await Self.parse(text)
            guard !Task.isCancelled else {
                break
            }
            switch incoming {
            case let .game(data):
                receive(gameData: data)
            case let .call(data):
                onCallData?(data)
            case let .live(decoded):
                onMessage?(decoded)
            case nil:
                break
            }
        }
    }

    /// What one relay message holds, parsed off the main actor.
    nonisolated enum Incoming: Sendable {
        case game(Data)
        case call(Data)
        case live(WidgetLiveMessage)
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
        case var .live(message):
            message.preparedUpserts = message.decodeUpserts()
            return message.isWithinLimits ? .live(message) : nil
        case nil:
            return nil
        }
    }
}

/// Tells a game or call message from a drawing message in the same parse that decodes it.
private nonisolated enum IncomingWrapper: Decodable {
    case game
    case call
    case live(WidgetLiveMessage)

    init(from decoder: any Decoder) throws {
        if (try? GameLiveEnvelopeTag(from: decoder)) != nil {
            self = .game
        } else if (try? CallLiveEnvelopeTag(from: decoder)) != nil {
            self = .call
        } else {
            self = try .live(WidgetLiveMessage(from: decoder))
        }
    }
}
