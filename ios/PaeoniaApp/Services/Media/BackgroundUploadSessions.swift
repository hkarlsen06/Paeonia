import Foundation
import os
import Synchronization

/// Gives files to iOS, which sends them also while Paeonia is paused or closed.
///
/// Every queued write has a session of its own, because iOS starts a closed app when everything in one session is
/// done. A message then goes as soon as its own files are there, whatever else is on its way.
nonisolated final class BackgroundUploadSessions: NSObject, UploadCarrying {
    /// `PaeoniaAppDelegate` gets this with the write's ID when iOS starts the app.
    static let identifierPrefix = "no.paeonia.app.upload."

    private struct State {
        var ended: (@Sendable (UploadTicket, UploadOutcome, Int64) -> Void)?
        var stoodStill: (@Sendable (UploadTicket, URL) -> Bool)?
        var sessions: [UUID: URLSession] = [:]
        var replies: [UUID: Data] = [:]
        var sent: [UUID: Int64] = [:]
        /// Sessions that have told everything since iOS last woke the app for them.
        var delivered: Set<UUID> = []
        /// The attempts that are with iOS, and how they are doing.
        var open: Set<UUID> = []
        var pace = UploadPace()
        var lookout: Task<Void, Never>?
    }

    /// Longer than any film needs on a slow connection. A file without a connection waits for one until then.
    private static let lifetime: TimeInterval = 24 * 60 * 60
    private static let longestReply = 65_536
    private static let logger = Logger(subsystem: "no.paeonia.app", category: "Sync")

    private let state = Mutex(State())
    /// For the files that start while the app isn't on the screen.
    private let hurried = HurriedUploads()

    var isHurrying: Bool { !hurried.isEmpty }

    func connect(
        _ ended: @escaping @Sendable (UploadTicket, UploadOutcome, Int64) -> Void,
        stoodStill: @escaping @Sendable (UploadTicket, URL) -> Bool
    ) {
        state.withLock { ($0.ended, $0.stoodStill) = (ended, stoodStill) }
    }

    func begin(_ file: URL, to address: URL, ticket: UploadTicket) {
        var request = URLRequest(url: address)
        request.httpMethod = "POST"
        request.setValue(EncryptedMedia.mimeType, forHTTPHeaderField: "Content-Type")
        let ready = request
        let isTaken = hurried.take(file, request, ticket: ticket) { [weak self] outcome, sent in
            self?.state.withLock(\.ended)?(ticket, outcome, sent)
        } handOver: { [weak self] sent in
            self?.state.withLock { $0.sent[ticket.attempt] = sent }
            self?.start(file, ready, ticket: ticket)
        }
        if !isTaken { start(file, request, ticket: ticket) }
    }

    private func start(_ file: URL, _ request: URLRequest, ticket: UploadTicket) {
        let task = session(for: ticket.operation).uploadTask(with: request, fromFile: file)
        task.taskDescription = (try? JSONEncoder().encode(ticket)).flatMap { String(data: $0, encoding: .utf8) }
        task.countOfBytesClientExpectsToReceive = 200
        task.resume()
        follow([ticket])
    }

    func underway(of tickets: Set<UploadTicket>) async -> Set<UploadTicket> {
        let operations = Set(tickets.map(\.operation))
        var found = hurried.tickets(of: operations)
        for operation in operations {
            let tasks = await session(for: operation).allTasks
            // One that ended while the app was closed tells `didCompleteWithError` in a moment.
            for task in tasks where task.state == .running || task.state == .suspended {
                if let ticket = Self.ticket(of: task) { found.insert(ticket) }
            }
        }
        // Before the wait, so the end of one in that second is noticed.
        follow(found.subtracting(hurried.tickets(of: operations)))
        // iOS delivers what happened while the app was closed right after a session is there again.
        if !tickets.isSubset(of: found) { try? await Task.sleep(for: .seconds(1)) }
        return found
    }

    func stop(_ tickets: Set<UploadTicket>) async {
        hurried.cancel(where: tickets.contains)
        for operation in Set(tickets.map(\.operation)) {
            for task in await session(for: operation).allTasks {
                guard let ticket = Self.ticket(of: task), tickets.contains(ticket) else { continue }
                _ = state.withLock { $0.open.remove(ticket.attempt) }
                task.taskDescription = nil
                task.cancel()
            }
        }
    }

    func cancel(_ operations: Set<UUID>) async {
        hurried.cancel { operations.contains($0.operation) }
        for operation in operations {
            let session = session(for: operation)
            state.withLock { $0.sessions[operation] = nil }
            for task in await session.allTasks {
                if let ticket = Self.ticket(of: task) { _ = state.withLock { $0.open.remove(ticket.attempt) } }
                task.taskDescription = nil
                task.cancel()
            }
            session.invalidateAndCancel()
        }
    }

    /// Usually a few milliseconds. The limit is for a session that iOS has nothing to tell about after all.
    func receive(_ identifier: String) async {
        let name = identifier.dropFirst(Self.identifierPrefix.count)
        guard let operation = UUID(uuidString: String(name)) else { return }
        _ = session(for: operation)
        let deadline = ContinuousClock.now + .seconds(3)
        while state.withLock({ $0.delivered.remove(operation) }) == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func release(_ operation: UUID) {
        let session = state.withLock { $0.sessions.removeValue(forKey: operation) }
        // A file can still be on its way here when the transfer that this one replaced got there after all.
        session?.invalidateAndCancel()
    }

    private func session(for operation: UUID) -> URLSession {
        state.withLock { state in
            if let session = state.sessions[operation] { return session }
            let configuration = URLSessionConfiguration.background(
                withIdentifier: Self.identifierPrefix + operation.uuidString
            )
            configuration.sessionSendsLaunchEvents = true
            configuration.isDiscretionary = false
            configuration.timeoutIntervalForResource = Self.lifetime
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            state.sessions[operation] = session
            return session
        }
    }

    private static func ticket(of task: URLSessionTask) -> UploadTicket? {
        task.taskDescription.flatMap { try? JSONDecoder().decode(UploadTicket.self, from: Data($0.utf8)) }
    }
}

nonisolated extension BackgroundUploadSessions: URLSessionDataDelegate {
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let ticket = Self.ticket(of: dataTask) else { return }
        state.withLock { state in
            var reply = state.replies[ticket.attempt] ?? Data()
            guard reply.count + data.count <= Self.longestReply else { return }
            reply.append(data)
            state.replies[ticket.attempt] = reply
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let ticket = Self.ticket(of: task) else { return }
        let (outcome, sent, ended) = state.withLock { state in
            state.open.remove(ticket.attempt)
            let reply = state.replies.removeValue(forKey: ticket.attempt)
            let outcome = Self.outcome(of: task, reply: reply ?? Data(), error: error)
            if outcome.isStored { state.pace.fileArrived() }
            return (outcome, state.sent.removeValue(forKey: ticket.attempt), state.ended)
        }
        ended?(ticket, outcome, sent ?? task.countOfBytesSent)
    }

    /// Comes before the end. There is one transaction for each time iOS started the file over.
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let ticket = Self.ticket(of: task) else { return }
        let sent = metrics.transactionMetrics.reduce(0) { $0 + $1.countOfRequestBodyBytesSent }
        state.withLock { $0.sent[ticket.attempt, default: 0] += sent }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        state.withLock { state in
            guard let operation = state.sessions.first(where: { $0.value === session })?.key else { return }
            state.delivered.insert(operation)
        }
    }

    private static func outcome(of task: URLSessionTask, reply: Data, error: (any Error)?) -> UploadOutcome {
        if let error { return .lost((error as? URLError)?.errorCode ?? URLError.Code.unknown.rawValue) }
        return UploadOutcome(task.response, reply: reply)
    }
}

// MARK: - Standstill

nonisolated extension BackgroundUploadSessions {
    /// Each time a transfer breaks off, iOS waits longer before it goes on, up to 12 minutes, also while the app is on
    /// the screen and the connection is fine again. A new transfer starts within seconds, and iOS starts over from the
    /// first byte in any case (measured against a server that hung up, 2026-12-29). So one that stands still gets a new
    /// one in its place.
    private func follow(_ tickets: Set<UploadTicket>) {
        state.withLock { state in
            state.open.formUnion(tickets.map(\.attempt))
            guard !state.open.isEmpty, state.lookout == nil else { return }
            state.lookout = Task { [weak self] in
                repeat {
                    try? await Task.sleep(for: UploadPace.interval)
                } while await self?.replaceStandstills() == true
            }
        }
    }

    /// Returns false when nothing is on its way.
    private func replaceStandstills() async -> Bool {
        let sessions = state.withLock { state -> [URLSession]? in
            guard state.open.isEmpty else { return Array(state.sessions.values) }
            (state.lookout, state.pace) = (nil, UploadPace())
            return nil
        }
        guard let sessions else { return false }
        guard hurried.isOnScreen else { return true }
        var tasks: [UUID: (ticket: UploadTicket, task: URLSessionTask)] = [:]
        for session in sessions {
            for task in await session.allTasks {
                if let ticket = Self.ticket(of: task) { tasks[ticket.attempt] = (ticket, task) }
            }
        }
        let isOffline = await NetworkPathSnapshot.isOffline()
        let (still, stoodStill) = state.withLock { [tasks] state in
            let transfers = tasks.mapValues {
                UploadPace.Transfer(sent: $0.task.countOfBytesSent, size: $0.task.countOfBytesExpectedToSend)
            }
            return (state.pace.standstills(in: transfers, isOffline: isOffline, at: Date()), state.stoodStill)
        }
        for (ticket, task) in still.compactMap({ tasks[$0] }) {
            let isOver = task.originalRequest?.url.flatMap { stoodStill?(ticket, $0) } ?? true
            if isOver { task.cancel() }
        }
        return true
    }
}

/// Tells when nothing has moved for too long. It is asked every `interval` while the app is on the screen.
nonisolated struct UploadPace {
    struct Transfer {
        let sent: Int64
        let size: Int64
    }

    static let interval: Duration = .seconds(10)

    private var sent: [UUID: Int64] = [:]
    private var movedAt = Date.distantPast
    private var askedAt = Date.distantPast
    private var patience = 1.0

    /// The transfers that should start over. While one of them moves the connection works, and the others may only
    /// wait for their turn. Each time takes twice as long as the one before, so a file that is just slow gets there.
    mutating func standstills(in transfers: [UUID: Transfer], isOffline: Bool, at now: Date) -> Set<UUID> {
        defer { askedAt = now }
        let sent = transfers.mapValues(\.sent)
        // Nobody asked while the app was away, so the wait starts now.
        guard sent == self.sent, !isOffline, now.timeIntervalSince(askedAt) < 30 else {
            (self.sent, movedAt) = (sent, now)
            return []
        }
        let wait = now.timeIntervalSince(movedAt) / patience
        // The last megabyte counts as sent long before a slow connection has taken it.
        let still = transfers.filter { wait >= ($0.value.size > 0 && $0.value.sent >= $0.value.size ? 300 : 60) }
        if !still.isEmpty { patience *= 2 }
        return Set(still.keys)
    }

    /// The connection works, so what stands still now gets a new start as soon as the first one did.
    mutating func fileArrived() {
        patience = 1
    }
}

nonisolated extension UploadOutcome {
    init(_ response: URLResponse?, reply: Data) {
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            self = .lost(URLError.Code.badServerResponse.rawValue)
            return
        }
        self = if (200..<300).contains(status), let id = PaeoniaConvexClient.storageID(in: reply) {
            .stored(id)
        } else {
            .refused(status: status, body: String(bytes: reply.prefix(500), encoding: .utf8) ?? "")
        }
    }
}
