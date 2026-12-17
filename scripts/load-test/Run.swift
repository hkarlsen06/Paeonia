import Foundation

/// Two foregrounded phones for a fixed time. Each follows its own screen schedule (chat, us, games), which
/// the subscription process follows too. Rates come from the app: presence every 12 s, open chat every
/// 10 s, game presence every 30 s, location and battery every minute, relay pings every 5 s.
extension Pair {
    func run(_ plan: Couple.Run) async throws {
        try await open()
        let thread = try await coupleThread(devices[0])
        for device in devices { await attempt(device, "daily") { try await self.answerDaily(device) } }
        try await startGames(devices[0])
        let wait = Double(plan.start - Log.now()) / 1_000
        if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        let end = ContinuousClock.now + .seconds(plan.seconds)
        await withTaskGroup(of: Void.self) { group in
            for device in devices {
                group.addTask { await self.heartbeat(device, until: end) }
                group.addTask { await self.status(device, until: end) }
                group.addTask { await self.presenceRelay(device, until: end) }
                group.addTask { await self.media(device, plan, until: end) }
                group.addTask { await self.screens(device, plan, thread: thread, until: end) }
            }
        }
        Log.event(["k": "relaycount", "c": couple, "sent": relaySent, "received": relayReceived])
        for device in devices {
            await attempt(device, "leave") {
                try await device.send("appPresence:set_app_presence", [
                    "p_present": false, "p_drawing": false, "p_memory_photo": nil,
                ])
            }
        }
    }

    /// Errors from calls are already logged with their path. Anything else is logged here.
    func attempt(_ device: Device, _ what: String, _ body: () async throws -> Void) async {
        do { try await body() } catch is CancellationError {} catch {
            if (error as? PaeoniaConvexError) == nil, !(error is URLError) {
                Log.event(["k": "err", "c": couple, "d": device.slot, "what": what, "err": Log.describe(error)])
            }
        }
    }

    func pause(_ seconds: Double, until end: ContinuousClock.Instant) async -> Bool {
        let wake = min(ContinuousClock.now + .seconds(seconds), end)
        try? await Task.sleep(until: wake)
        return ContinuousClock.now < end
    }

    private func heartbeat(_ device: Device, until end: ContinuousClock.Instant) async {
        repeat {
            await attempt(device, "presence") {
                try await device.send("appPresence:set_app_presence", [
                    "p_present": true, "p_drawing": .bool(self.drawing[device.slot]), "p_memory_photo": nil,
                ])
            }
        } while await pause(12, until: end)
    }

    private func status(_ device: Device, until end: ContinuousClock.Instant) async {
        guard await pause(Double.random(in: 0...60), until: end) else { return }
        repeat {
            await attempt(device, "location") { try await self.reportLocation(device) }
            await attempt(device, "battery") { try await self.reportBattery(device) }
        } while await pause(60, until: end)
    }

    private func media(_ device: Device, _ plan: Couple.Run, until end: ContinuousClock.Instant) async {
        var nextPhoto = ContinuousClock.now + .seconds(Double.random(in: 0...plan.photoEvery))
        var nextNote = ContinuousClock.now + .seconds(Double.random(in: 0...plan.noteEvery))
        while ContinuousClock.now < end {
            let wake = min(nextPhoto, nextNote)
            guard await pause(ContinuousClock.now.duration(to: wake).seconds, until: end) else { return }
            if ContinuousClock.now >= nextPhoto {
                nextPhoto = .now + .seconds(plan.photoEvery)
                await attempt(device, "photo") {
                    let story = try await self.postPhoto(device)
                    self.inbox[1 - device.slot].append(.story(story, author: device.userID))
                }
            }
            if ContinuousClock.now >= nextNote {
                nextNote = .now + .seconds(plan.noteEvery)
                await attempt(device, "note") { try await self.setNote(device) }
            }
        }
    }

    private func screens(
        _ device: Device, _ plan: Couple.Run, thread: UUID, until end: ContinuousClock.Instant
    ) async {
        let start = ContinuousClock.now
        let segments = plan.schedule[device.slot]
        for (index, segment) in segments.enumerated() {
            let stop = index + 1 < segments.count ? min(start + .seconds(segments[index + 1].at), end) : end
            guard ContinuousClock.now < stop else { continue }
            switch segment.screen {
            case "chat": await chatScreen(device, plan, thread: thread, until: stop)
            case "games": await gamesScreen(device, until: stop)
            default: await usScreen(device, until: stop)
            }
        }
    }

    /// Opens the partner's photos and acknowledges the partner's messages as they arrive.
    private func drain(_ device: Device, thread: UUID?, reading: Bool) async {
        let events = inbox[device.slot]
        inbox[device.slot].removeAll()
        var latest: UUID?
        for event in events {
            switch event {
            case let .message(id): latest = id
            case let .story(story, author):
                await attempt(device, "open photo") { try await self.openPhoto(device, story: story, author: author) }
            case .move: break
            }
        }
        if let latest, let thread, reading {
            try? await Task.sleep(for: .milliseconds(Int.random(in: 200...600)))
            await attempt(device, "read") {
                try await device.send("chatPresence:mark_thread_read", [
                    "p_thread_id": .id(thread), "p_message_id": .id(latest),
                ])
            }
        } else if let latest {
            inbox[device.slot].append(.message(latest))
        }
    }

    private func chatScreen(
        _ device: Device, _ plan: Couple.Run, thread: UUID, until stop: ContinuousClock.Instant
    ) async {
        guard let couple = try? device.identity.coupleID else { return }
        let open: (Bool) -> JSON = { ["p_couple_id": .id(couple), "p_subject_kind": "couple", "p_is_open": .bool($0)] }
        var nextOpen = ContinuousClock.now
        var nextMessage = ContinuousClock.now + .seconds(Double.random(in: plan.chatGap[0]...plan.chatGap[1]))
        while ContinuousClock.now < stop {
            if ContinuousClock.now >= nextOpen {
                nextOpen = .now + .seconds(10)
                await attempt(device, "chat open") { try await device.send("chatPresence:set_chat_open", open(true)) }
            }
            await drain(device, thread: thread, reading: true)
            if ContinuousClock.now >= nextMessage {
                nextMessage = .now + .seconds(Double.random(in: plan.chatGap[0]...plan.chatGap[1]))
                let typing: (Bool) -> JSON = {
                    ["p_couple_id": .id(couple), "p_subject_kind": "couple", "p_is_typing": .bool($0)]
                }
                await attempt(device, "typing") { try await device.send("chatPresence:set_chat_typing", typing(true)) }
                try? await Task.sleep(for: .seconds(Double.random(in: 1.5...3)))
                await attempt(device, "send") {
                    let id = try await self.sendMessage(device, thread: thread)
                    self.inbox[1 - device.slot].append(.message(id))
                }
                await attempt(device, "typing") { try await device.send("chatPresence:set_chat_typing", typing(false)) }
            }
            guard await pause(0.5, until: stop) else { break }
        }
        await attempt(device, "chat close") { try await device.send("chatPresence:set_chat_open", open(false)) }
    }

    private func gamesScreen(_ device: Device, until stop: ContinuousClock.Instant) async {
        let presence: (Bool) -> JSON = { ["p_kind": "connect_four", "p_present": .bool($0)] }
        var nextPresence = ContinuousClock.now
        var nextLook = ContinuousClock.now
        while ContinuousClock.now < stop {
            if ContinuousClock.now >= nextPresence {
                nextPresence = .now + .seconds(30)
                await attempt(device, "game presence") { try await device.send("games:set_game_presence", presence(true)) }
            }
            let moved = inbox[device.slot].contains { if case .move = $0 { true } else { false } }
            inbox[device.slot].removeAll { if case .move = $0 { true } else { false } }
            await drain(device, thread: nil, reading: false)
            if moved || ContinuousClock.now >= nextLook {
                nextLook = .now + .seconds(15)
                try? await Task.sleep(for: .seconds(Double.random(in: 2...6)))
                await attempt(device, "move") {
                    switch try await self.playTurn(device) {
                    case .moved: self.inbox[1 - device.slot].append(.move)
                    case .finished:
                        try await self.rematch(device)
                        self.inbox[1 - device.slot].append(.move)
                    case .waiting: break
                    }
                }
            }
            guard await pause(0.5, until: stop) else { break }
        }
        await attempt(device, "game presence") { try await device.send("games:set_game_presence", presence(false)) }
    }

    private func usScreen(_ device: Device, until stop: ContinuousClock.Instant) async {
        await attempt(device, "canvas") {
            try await self.canvas(device, until: stop) { await self.drain(device, thread: nil, reading: false) }
        }
        // A refused ticket still leaves the person on the tab until the next screen.
        while await pause(1, until: stop) { await drain(device, thread: nil, reading: false) }
    }
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
