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

    private func connect(_ ticket: Ticket) -> URLSessionWebSocketTask {
        var request = URLRequest(url: ticket.url)
        request.setValue("Bearer " + ticket.ticket, forHTTPHeaderField: "Authorization")
        let socket = URLSession.paeonia.webSocketTask(with: request)
        socket.maximumMessageSize = 4 * 1_024 * 1_024 + 64 * 1_024
        socket.resume()
        return socket
    }

    /// A ticket on every connect, a ping every 5 s, and a new session before the relay's 10 minutes end.
    func presenceRelay(_ device: Device, until end: ContinuousClock.Instant) async {
        while ContinuousClock.now < end {
            var opened: URLSessionWebSocketTask?
            await attempt(device, "presence ticket") {
                let ticket: Ticket? = try await device.mutation("appPresence:create_presence_live_ticket")
                opened = ticket.map(self.connect)
            }
            guard let socket = opened else {
                guard await pause(30, until: end) else { return }
                continue
            }
            let renew = min(ContinuousClock.now + .seconds(570), end)
            let listener = Task { while (try? await socket.receive()) != nil {} }
            var failed = false
            while !failed {
                do { try await socket.send(.string("ping")) } catch {
                    Log.event(["k": "err", "c": couple, "d": device.slot, "what": "presence relay", "err": Log.describe(error)])
                    failed = true
                }
                if !(await pause(5, until: renew)) { break }
            }
            listener.cancel()
            socket.cancel(with: .normalClosure, reason: nil)
            if failed, !(await pause(Double.random(in: 1...5), until: end)) { return }
        }
    }

    /// Joins the couple's canvas, says hello every 5 s and draws strokes for about half of the visit.
    func canvas(_ device: Device, until stop: ContinuousClock.Instant, tick: () async -> Void) async throws {
        guard let couple = try device.identity.coupleID else { return }
        let ticket: Ticket = try await device.mutation(
            "widget:create_widget_live_ticket", ["p_couple_id": .string(couple.uuidString)]
        )
        let socket = connect(ticket)
        let listener = Task { await self.listen(device, socket) }
        defer {
            listener.cancel()
            socket.cancel(with: .normalClosure, reason: nil)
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
            try await socket.send(.string(sealed))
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
    private func listen(_ device: Device, _ socket: URLSessionWebSocketTask) async {
        let partner = partner(of: device).userID
        while let message = try? await socket.receive() {
            guard case let .string(text) = message, text.hasPrefix("p1.s."),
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
