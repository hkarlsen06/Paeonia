import Foundation

/// WebSockets are real, on loopback. Only control frames and encrypted text cross them.
struct Room {
    private nonisolated struct Ticket: Decodable {
        let url: URL
        let ticket: String
    }

    private struct Control: Decodable {
        let type: String
        let peers: Int?
        let id: String
    }

    let channel: LiveRelayRoom
    let senderID: String
    let sender: URLSessionWebSocketTask
    let receiver: URLSessionWebSocketTask

    static func join(_ channel: LiveRelayRoom, _ alice: Device, _ bob: Device, call: UUID) async throws -> Room {
        let (sender, id) = try await connect(alice.client, channel: channel, call: call, peers: 0)
        let (receiver, _) = try await connect(bob.client, channel: channel, call: call, peers: 1)
        let joined = try await JSONDecoder().decode(Control.self, from: Data(text(sender).utf8))
        try require(joined.type == "joined", "peer arrival")
        return Room(channel: channel, senderID: id, sender: sender, receiver: receiver)
    }

    private static func ticket(
        _ client: PaeoniaConvexClient, channel: LiveRelayRoom, call: UUID
    ) async throws -> Ticket {
        switch channel {
        case .call:
            try await client.mutation("calls:create_call_live_ticket", args: ["p_call_id": call.encryptionID])
        case .canvas:
            try await client.mutation("widget:create_widget_live_ticket")
        case let .game(game):
            try await client.mutation("games:create_game_live_ticket", args: ["p_kind": game.relayChannel])
        case .presence:
            try await client.mutation("appPresence:create_presence_live_ticket")
        }
    }

    // Use the same account login and live call as the approved replacement.
    // Only a server refusal counts. A local lock or a transport error fails the test.
    func requireDenied(to retired: Device, call: UUID) async throws {
        do {
            _ = try await Self.ticket(retired.client, channel: channel, call: call)
            throw Failure("retired installation received a fresh ticket")
        } catch let PaeoniaConvexError.server(code, _) where code == PaeoniaConvexError.accessDeniedCode {}
    }

    private static func connect(
        _ client: PaeoniaConvexClient, channel: LiveRelayRoom, call: UUID, peers: Int
    ) async throws -> (URLSessionWebSocketTask, String) {
        let ticket = try await Self.ticket(client, channel: channel, call: call)
        let url = ticket.url
        try require(url.scheme == "ws" && url.host == "127.0.0.1" && url.port != nil && url.path == "/canvas", "loopback room")
        var request = URLRequest(url: url)
        request.setValue("Bearer " + ticket.ticket, forHTTPHeaderField: "Authorization")
        let socket = URLSession(configuration: .ephemeral).webSocketTask(with: request)
        socket.resume()
        let welcome = try await JSONDecoder().decode(Control.self, from: Data(text(socket).utf8))
        try require(welcome.type == "welcome" && welcome.peers == peers, "peer count within epoch")
        return (socket, welcome.id)
    }

    static func text(_ socket: URLSessionWebSocketTask) async throws -> String {
        guard case .string(let wire) = try await socket.receive() else { throw Failure("expected text") }
        return wire
    }

    func close() {
        sender.cancel(with: .normalClosure, reason: nil)
        receiver.cancel(with: .normalClosure, reason: nil)
    }

    // A reply on the same socket follows every frame already queued on it.
    func requireIsolated() async throws {
        for socket in [sender, receiver] {
            try await socket.send(.string("ping"))
            try require(try await Self.text(socket) == "pong", "no traffic from new epoch")
        }
    }

    func requireRevoked() async throws {
        for socket in [sender, receiver] {
            while socket.closeCode == .invalid {
                guard let wire = try? await Self.text(socket) else { break }
                let control = try JSONDecoder().decode(Control.self, from: Data(wire.utf8))
                try require(control.type == "left", "no new epoch frames in old room")
            }
            try require(socket.closeCode.rawValue == 4_004, "revoked socket close")
        }
    }

    // Burst before reading to check order, not just one round trip.
    func deliver(_ messages: [String], reverse: Bool = false) async throws -> [String] {
        for message in messages {
            try await (reverse ? receiver : sender).send(.string(message))
        }
        var forwarded = [String]()
        for message in messages {
            let received = try await Self.text(reverse ? sender : receiver)
            try require(received == message, "relay preserved order and bytes")
            forwarded.append(received)
        }
        return forwarded
    }

    func burst(from a: Device, to b: Device) async throws -> String {
        let item = UUID()
        let marker = item.uuidString
        let frames: [String]
        switch channel {
        case .canvas:
            frames = (1...6).map { index in
                #"{"type":"live","id":"\#(marker)","ink":"pen","color":[0.2,0.4,0.3,1],"side":1024,"points":[[\#(index),125,0.0\#(index),0,1.5]]}"#
            } + [#"{"type":"liveEnd","id":"\#(marker)"}"#]
        case .game:
            frames = try [GameLiveReaction.love, .laugh].map { reaction in
                let message = DrawAndGuessLiveMessage.reaction(round: item, reaction: reaction)
                let frame = GameLiveEnvelope(game: DrawAndGuessLiveMessage.game, message: message)
                return try String(decoding: JSONEncoder().encode(frame), as: UTF8.self)
            }
        case .presence:
            frames = [true, false].map { here in
                #"{"presence":{"from":"\#(senderID)","here":\#(here),"place":{"memory":{"_0":"\#(marker)"}}}}"#
            }
        case .call:
            throw Failure("call signaling requires CallSignalSeal")
        }
        var tx = LiveFrameSeal(room: channel, encryption: a.client.encryption)
        var rx = LiveFrameSeal(room: channel, encryption: b.client.encryption)
        let burst = try frames.map { try tx.seal($0) }
        try require(burst.allSatisfy { $0.hasPrefix("p1.s.") && !$0.contains(marker) && !$0.contains("\"points\"") }, "hidden live content")
        let received = try await deliver(burst)
        let source = try a.client.encryption.requireIdentity()
        for (index, wire) in received.enumerated() {
            let opened = try LiveFrameSeal.open(wire, room: channel, encryption: b.client.encryption)
            try require(opened.device == source.deviceID && opened.sequence == index + 1, "current device and sequence")
            try require(try rx.admit(opened) == frames[index], "authenticated live content")
        }
        let first = try LiveFrameSeal.open(received[0], room: channel, encryption: b.client.encryption)
        do {
            _ = try rx.admit(first)
            throw Failure("live duplicate accepted")
        } catch LiveFrameSeal.Refusal.replayed {}
        return received[0]
    }
}

/// Keep both sets of connections open to observe the transition before revocation arrives.
struct Channels {
    let first: Device
    let second: Device
    let call: UUID
    let rooms: [Room]

    init(_ first: Device, _ second: Device, call: UUID) async throws {
        self.first = first
        self.second = second
        self.call = call
        try await first.client.mutation("fixture:ring")
        var joined = [Room]()
        for channel: LiveRelayRoom in [.canvas, .game(.drawAndGuess), .presence, .call] {
            joined.append(try await Room.join(channel, first, second, call: call))
        }
        rooms = joined
    }

    func exchange() async throws -> (canvas: String, offer: Data) {
        var canvas: String?
        var offer: Data?
        for room in rooms {
            if room.channel == .call {
                offer = try await room.negotiate(call, between: first, and: second)
            } else {
                let wire = try await room.burst(from: first, to: second)
                if room.channel == .canvas { canvas = wire }
            }
        }
        guard let canvas, let offer else { throw Failure("missing channel") }
        return (canvas, offer)
    }
}
