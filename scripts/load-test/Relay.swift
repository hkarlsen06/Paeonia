import Foundation

/// What a live frame holds once sealed, as LiveFrameSeal in the app builds it.
nonisolated struct LiveSealedFrame: Codable, Sendable {
    let sentAt: Int64
    let frame: String
    enum CodingKeys: String, CodingKey { case sentAt = "sent_at", frame }
}

/// The relay at relay.paeonia.no: the presence room every foregrounded phone keeps open, and the
/// widget canvas room on the Us tab, where one person draws and the partner watches.
extension Pair {
    nonisolated struct Ticket: Decodable {
        let url: URL
        let ticket: String
    }

    private func connect(_ ticket: Ticket) throws -> RelaySocket {
        try relay.open(ticket.url, ticket: ticket.ticket)
    }

    /// A ticket on every connect, a ping every 5 s, and a new session before the relay's 10 minutes end.
    func presenceRelay(_ device: Device, until end: ContinuousClock.Instant) async {
        while ContinuousClock.now < end {
            var opened: RelaySocket?
            await attempt(device, "presence ticket") {
                let ticket: Ticket? = try await device.mutation("appPresence:create_presence_live_ticket")
                opened = try ticket.map(self.connect)
            }
            guard let socket = opened else {
                guard await pause(30, until: end) else { return }
                continue
            }
            let renew = min(ContinuousClock.now + .seconds(570), end)
            let listener = Task { for await _ in socket.messages {} }
            var failure: String?
            while failure == nil {
                do { try socket.send("ping") } catch {
                    failure = Log.describe(error)
                    break
                }
                if !(await pause(5, until: renew)) { break }
            }
            if let failure {
                Log.event(["k": "err", "c": couple, "d": device.slot, "what": "presence relay", "err": failure])
            }
            listener.cancel()
            socket.close()
            if failure != nil, !(await pause(Double.random(in: 1...5), until: end)) { return }
        }
    }

    /// Joins the couple's canvas, says hello every 5 s and draws strokes for about half of the visit.
    func canvas(_ device: Device, until stop: ContinuousClock.Instant, tick: () async -> Void) async throws {
        guard let couple = try device.identity.coupleID else { return }
        let ticket: Ticket = try await device.mutation(
            "widget:create_widget_live_ticket", ["p_couple_id": .string(couple.uuidString)]
        )
        let socket = try connect(ticket)
        let listener = Task { await self.listen(device, socket) }
        defer {
            listener.cancel()
            socket.close()
            drawing[device.slot] = false
        }
        let session = UUID()
        var sequence = 0
        func send(_ frame: String) async throws {
            sequence += 1
            let sent = Log.now()
            let binding = ContentBinding("live_frame", object: "canvas", revision: "\(session.uuidString):\(sequence)")
            let payload = try JSONEncoder().encode(LiveSealedFrame(sentAt: sent, frame: frame))
            let sealed = try device.client.encryption.sealEphemeral(payload, for: binding)
            frames[binding.revision] = sent
            try socket.send(sealed)
            relaySent += 1
        }
        let hello = #"{"type":"hello","role":"watch"}"#
        var nextHello = ContinuousClock.now
        while ContinuousClock.now < stop {
            if ContinuousClock.now >= nextHello {
                nextHello = .now + .seconds(5)
                try await send(hello)
            }
            await tick()
            guard Bool.random() else {
                guard await pause(Double.random(in: 1...3), until: stop) else { break }
                continue
            }
            drawing[device.slot] = true
            let stroke = UUID().uuidString
            let frameCount = Int.random(in: 30...75)
            for index in 0..<frameCount where ContinuousClock.now < stop {
                let points = (0..<Int.random(in: 2...4)).map { offset in
                    let t = Double(index * 3 + offset) / 120
                    return "[\(Double.random(in: 0...300).rounded()),\(Double.random(in: 0...300).rounded()),\(t),1.571,1.2]"
                }
                try await send(##"{"type":"live","id":"\##(stroke)","ink":"pen","color":"#E0457B","side":300,"points":[\##(points.joined(separator: ","))]}"##)
                try await Task.sleep(for: .milliseconds(33))
            }
            try await send(#"{"type":"liveEnd","id":"\#(stroke)"}"#)
            let drawingBytes = Data((0..<2_048).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
            try await send(#"{"type":"ops","upserts":["\#(drawingBytes)"],"removals":[]}"#)
            drawing[device.slot] = false
            if frames.count > 20_000 { frames.removeAll() }
            guard await pause(Double.random(in: 1...3), until: stop) else { break }
        }
    }

    /// Opens each frame the partner sealed, as the app does, and times every fifth one from its sending.
    private func listen(_ device: Device, _ socket: RelaySocket) async {
        let partner = partner(of: device).userID
        for await text in socket.messages {
            guard text.hasPrefix("p1.s."),
                  let header = try? device.client.encryption.inspect(text), header.author == partner,
                  header.binding.kind == "live_frame", let sent = frames.removeValue(forKey: header.binding.revision)
            else { continue }
            let latency = Log.now() - sent
            let verified = (try? device.client.encryption.open(text, for: header.binding, author: partner)) != nil
            relayReceived += 1
            if relayReceived % 5 == 0 || !verified {
                Log.event(["k": "relay", "c": couple, "d": device.slot, "ms": latency, "ok": verified])
            }
        }
    }
}

/// The relay sockets of this process, held by relay.mjs: Foundation's WebSocket task on Linux busy-polls
/// and spends most of a core per open socket. Started on the first socket, so pairing and history run
/// without it. Frames cross the pipe already sealed.
final class RelayHelper {
    private let script: String
    private var input: FileHandle?
    private var streams: [Int: AsyncStream<String>.Continuation] = [:]
    private(set) var ended: [Int: String] = [:]
    private var next = 0

    init(script: String) {
        self.script = script
    }

    func open(_ url: URL, ticket: String) throws -> RelaySocket {
        let input = try started()
        next += 1
        let (messages, continuation) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .unbounded)
        streams[next] = continuation
        try write(input, ["op": "open", "id": next, "url": url.absoluteString, "ticket": ticket])
        return RelaySocket(id: next, helper: self, messages: messages)
    }

    func send(_ id: Int, _ text: String) throws {
        if let reason = ended[id] { throw Couple.Stop(stage: "relay " + reason) }
        try write(try started(), ["op": "send", "id": id, "text": text])
    }

    func close(_ id: Int) {
        guard ended[id] == nil, let input else { return }
        ended[id] = "closed"
        streams.removeValue(forKey: id)?.finish()
        try? write(input, ["op": "close", "id": id])
    }

    private func started() throws -> FileHandle {
        if let input { return input }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", script]
        let toHelper = Pipe()
        let fromHelper = Pipe()
        process.standardInput = toHelper
        process.standardOutput = fromHelper
        let (chunks, feed) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
        fromHelper.fileHandleForReading.readabilityHandler = { @Sendable handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                feed.finish()
            } else {
                feed.yield(data)
            }
        }
        try process.run()
        Task {
            var buffer = Data()
            for await chunk in chunks {
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<newline]
                    buffer.removeSubrange(buffer.startIndex...newline)
                    self.received(line)
                }
            }
            for id in Array(self.streams.keys) { self.end(id, "helper exited") }
        }
        input = toHelper.fileHandleForWriting
        return toHelper.fileHandleForWriting
    }

    private func received(_ line: Data) {
        guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let id = (row["id"] as? NSNumber)?.intValue else { return }
        if let text = row["text"] as? String {
            streams[id]?.yield(text)
        } else if row["closed"] != nil {
            end(id, row["err"] as? String ?? "closed by relay")
        }
    }

    private func end(_ id: Int, _ reason: String) {
        if ended[id] == nil { ended[id] = reason }
        streams.removeValue(forKey: id)?.finish()
    }

    private func write(_ handle: FileHandle, _ command: [String: Any]) throws {
        var line = try JSONSerialization.data(withJSONObject: command)
        line.append(0x0A)
        try handle.write(contentsOf: line)
    }
}

/// One relay socket in relay.mjs: text in and out, like the app's WebSocket task.
final class RelaySocket {
    let id: Int
    let messages: AsyncStream<String>
    private let helper: RelayHelper

    init(id: Int, helper: RelayHelper, messages: AsyncStream<String>) {
        self.id = id
        self.helper = helper
        self.messages = messages
    }

    func send(_ text: String) throws { try helper.send(id, text) }
    func close() { helper.close(id) }
}
