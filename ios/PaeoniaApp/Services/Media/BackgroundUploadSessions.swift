import Foundation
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
        var sessions: [UUID: URLSession] = [:]
        var replies: [UUID: Data] = [:]
        var sent: [UUID: Int64] = [:]
        /// Sessions that have told everything since iOS last woke the app for them.
        var delivered: Set<UUID> = []
    }

    /// Longer than any film needs on a slow connection. A file without a connection waits for one until then.
    private static let lifetime: TimeInterval = 24 * 60 * 60
    private static let longestReply = 65_536

    private let state = Mutex(State())
    /// For the files that start while the app isn't on the screen.
    private let hurried = HurriedUploads()

    var isHurrying: Bool { !hurried.isEmpty }

    func connect(_ ended: @escaping @Sendable (UploadTicket, UploadOutcome, Int64) -> Void) {
        state.withLock { $0.ended = ended }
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
        // iOS delivers what happened while the app was closed right after a session is there again.
        if !tickets.isSubset(of: found) { try? await Task.sleep(for: .seconds(1)) }
        return found
    }

    func cancel(_ operations: Set<UUID>) async {
        hurried.cancel(operations)
        for operation in operations {
            let session = session(for: operation)
            state.withLock { state in
                for task in state.sessions where task.key == operation { state.sessions[task.key] = nil }
            }
            for task in await session.allTasks {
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
        session?.finishTasksAndInvalidate()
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
        let (reply, sent, ended) = state.withLock { state in
            let reply = state.replies.removeValue(forKey: ticket.attempt)
            return (reply, state.sent.removeValue(forKey: ticket.attempt), state.ended)
        }
        ended?(ticket, Self.outcome(of: task, reply: reply ?? Data(), error: error), sent ?? task.countOfBytesSent)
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
