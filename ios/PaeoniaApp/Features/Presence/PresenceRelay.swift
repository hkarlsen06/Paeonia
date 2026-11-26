import Foundation

/// What one phone tells the partner's phones in the couple's presence room on the relay
/// (`backend/docs/games-and-relay.md`). The relay forwards it as is. A phone sends it as it connects,
/// whenever it moves or leaves the front, and to a partner socket that joins.
nonisolated struct PresenceRelayMessage: Codable, Equatable, Sendable {
    struct Body: Codable, Equatable, Sendable {
        /// The sender's socket, from the relay's `welcome`, so the receiver can tell which socket
        /// leaves.
        var from: String
        /// Paeonia is in front. A phone in a call keeps its socket in the background and says false.
        var here: Bool
        var place: AppPlace?
    }

    var presence: Body
}

/// Why the relay says a partner socket left (`reason` on its `left` event).
nonisolated enum PresenceRelayLeave: String, Sendable {
    /// The phone closed it, or iOS did as the app was killed.
    case closed
    /// The phone stopped answering, such as when it lost its connection.
    case quiet
    /// The socket's session ended, and the phone connects again at once.
    case expired
    case replaced
    /// The presence room was revoked, as when either partner changes "Show when I'm here".
    case revoked
    case budget

    /// The partner is gone now. Otherwise their phone is likely to connect again within seconds.
    var isFinal: Bool {
        switch self {
        case .closed, .quiet, .budget: true
        case .expired, .replaced, .revoked: false
        }
    }
}

/// What the relay link reports.
nonisolated enum PresenceRelayEvent: Equatable, Sendable {
    /// `partnerSockets` is how many of the partner's sockets were in the room.
    case connected(socketID: String, partnerSockets: Int)
    /// The socket dropped. The link connects again by itself.
    case disconnected
    /// No relay is set up, or a ticket was refused, as while either partner hides their presence.
    case unavailable
    case partnerJoined(socketID: String)
    case partnerLeft(socketID: String, reason: PresenceRelayLeave?)
    case partner(PresenceRelayMessage.Body)
}

/// The partner as the presence room says it.
nonisolated enum RelayPartner: Equatable, Sendable {
    case here(AppPlace?)
    case away
}

/// The presence room as this phone sees it, from the link's events.
nonisolated struct PresenceRelayRoom: Equatable, Sendable {
    /// What a partner socket last said, and when.
    struct Report: Equatable, Sendable {
        var here: Bool
        var place: AppPlace?
        var at: Date
    }

    /// A socket of the partner's.
    enum Socket: Equatable, Sendable {
        /// Joined, and has not said where it is yet.
        case joined
        case reported(Report)
        /// Left for a reason the partner's phone usually comes back from. Until `until` it still counts.
        case leaving(was: Report, until: Date)
    }

    /// How long a partner socket that left for a reason it comes back from still counts.
    static let rejoinGrace: TimeInterval = 5
    /// How long the room waits for the partner's sockets that were there before this phone to say
    /// where they are. After that the server's rooms decide.
    static let reportWait: TimeInterval = 3

    private(set) var ownSocket: String?
    private(set) var sockets: [String: Socket] = [:]
    /// Partner sockets the welcome counted that have not said where they are, and until when the
    /// room waits for them.
    private(set) var awaitingPeers: Awaiting?

    struct Awaiting: Equatable, Sendable {
        var count: Int
        let until: Date

        /// One of them reported or left.
        var less: Awaiting? { count > 1 ? Awaiting(count: count - 1, until: until) : nil }
    }

    var isConnected: Bool { ownSocket != nil }

    mutating func apply(_ event: PresenceRelayEvent, now: Date) {
        switch event {
        case let .connected(socketID, partnerSockets):
            ownSocket = socketID
            sockets = [:]
            awaitingPeers = partnerSockets > 0
                ? Awaiting(count: partnerSockets, until: now.addingTimeInterval(Self.reportWait)) : nil
        case .disconnected, .unavailable:
            ownSocket = nil
            sockets = [:]
            awaitingPeers = nil
        case let .partnerJoined(socketID):
            if case .leaving = sockets[socketID] {} else if sockets[socketID] == nil { sockets[socketID] = .joined }
        case let .partnerLeft(socketID, reason):
            guard let socket = sockets.removeValue(forKey: socketID) else {
                awaitingPeers = awaitingPeers?.less
                return
            }
            if reason?.isFinal == false, case let .reported(report) = socket {
                sockets[socketID] = .leaving(was: report, until: now.addingTimeInterval(Self.rejoinGrace))
            }
        case let .partner(body):
            if sockets[body.from] == nil { awaitingPeers = awaitingPeers?.less }
            sockets[body.from] = .reported(Report(here: body.here, place: body.place, at: now))
            // A socket that comes back after its session ended takes the place of the one that left.
            sockets = sockets.filter { _, socket in if case .leaving = socket { false } else { true } }
        }
        expire(now: now)
    }

    /// Forgets the sockets whose grace ran out, and stops waiting for sockets that never reported.
    mutating func expire(now: Date) {
        sockets = sockets.filter { _, socket in
            if case let .leaving(_, until) = socket { until > now } else { true }
        }
        if let awaiting = awaitingPeers, awaiting.until <= now { awaitingPeers = nil }
    }

    /// The next time `expire` changes something.
    var nextDeadline: Date? {
        let leaving = sockets.values.compactMap { socket -> Date? in
            if case let .leaving(_, until) = socket { until } else { nil }
        }
        return (leaving + [awaitingPeers?.until].compactMap { $0 }).min()
    }

    /// Where the partner is, or nil while the room can't say: this phone is not connected, or a partner
    /// socket has not said where it is yet.
    var partner: RelayPartner? {
        guard isConnected else { return nil }
        let reported = sockets.values.compactMap { socket -> Report? in
            switch socket {
            case let .reported(report), let .leaving(report, _): report
            case .joined: nil
            }
        }
        if let newest = reported.filter(\.here).max(by: { $0.at < $1.at }) { return .here(newest.place) }
        let isWaiting = awaitingPeers != nil || sockets.values.contains(.joined)
        return isWaiting ? nil : .away
    }
}

/// The couple's presence room on the relay, for one run of the presence model. `PartnerPresenceGateway`
/// opens it.
@MainActor
protocol PresenceRelayLink: AnyObject {
    /// Every event, for one reader.
    var events: AsyncStream<PresenceRelayEvent> { get }
    /// Sends while connected. A message sent while offline is dropped, and the next connect sends again.
    func send(_ body: PresenceRelayMessage.Body)
    func close()
}

/// The presence room over `WidgetLiveConnection`.
@MainActor
final class LivePresenceRelayLink: PresenceRelayLink {
    let events: AsyncStream<PresenceRelayEvent>
    private let continuation: AsyncStream<PresenceRelayEvent>.Continuation
    private let connection: WidgetLiveConnection
    private let encoder = JSONEncoder()

    init(coupleID: UUID, client: PaeoniaConvexClient) {
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
        connection = WidgetLiveConnection(
            coupleID: coupleID,
            ticketProvider: { _ in try await client.mutation("appPresence:create_presence_live_ticket") },
            keepAlive: .presence)
        let continuation = continuation
        let decoder = JSONDecoder()
        connection.onMessage = { message in
            switch message.type {
            case .welcome:
                guard let id = message.id else { return }
                continuation.yield(.connected(socketID: id, partnerSockets: message.peers ?? 0))
            case .joined:
                guard let id = message.id else { return }
                continuation.yield(.partnerJoined(socketID: id))
            case .left:
                guard let id = message.id else { return }
                continuation.yield(.partnerLeft(socketID: id, reason: message.reason.flatMap(PresenceRelayLeave.init)))
            case .live, .liveEnd, .ops, .hello:
                break
            }
        }
        connection.onPresenceData = { data in
            guard let message = try? decoder.decode(PresenceRelayMessage.self, from: data) else { return }
            continuation.yield(.partner(message.presence))
        }
        connection.onDisconnect = { continuation.yield(.disconnected) }
        connection.onUnavailable = { continuation.yield(.unavailable) }
        connection.start()
    }

    func send(_ body: PresenceRelayMessage.Body) {
        guard let data = try? encoder.encode(PresenceRelayMessage(presence: body)) else { return }
        connection.send(presenceData: data)
    }

    func close() {
        connection.stop()
        continuation.finish()
    }
}
