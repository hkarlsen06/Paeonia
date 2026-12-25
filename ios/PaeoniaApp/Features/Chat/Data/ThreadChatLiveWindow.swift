import Foundation

/// The newest page of an open chat, put together from small results.
///
/// Convex sends a query's whole result again whenever any part of it changes, so following the page
/// itself costs 50 messages for each new one. The live query sends the newest few messages in full
/// and names every message of the page by id and digest. The digest covers everything the server
/// sends of a message, so one this phone already has under that name is current, and one it lacks
/// is read by id. A phone that lacks most of them, as when the chat opens, reads the page with the
/// arguments the chat's first load used, so the server has that result ready. The page that comes
/// out is the one the server would have sent whole.
///
/// The messages stay as the server sealed them. Each page is verified and opened in full with the
/// keys of that moment, like any other live result.
nonisolated struct ThreadChatLiveWindow {
    /// How many of the newest messages each result carries in full. Two, so that both partners
    /// writing at once needs no second read.
    static let newestCount = 2

    /// The sealed messages of the page as JSON, by the name the server gives them.
    private var rows: [String: Data] = [:]
    /// The newest result, until its page is taken.
    private var waiting: (names: [String], hasMore: Bool)?

    mutating func receive(_ result: Data) throws {
        let fields = try keep(result)
        guard let hasMore = fields["has_more"] as? Bool else { throw LiveQueryError.decoding }
        // A chat the reader may no longer open comes as an empty page without names.
        waiting = (fields["window"] as? [String] ?? [], hasMore)
    }

    /// Keeps the messages of a result.
    @discardableResult
    mutating func keep(_ result: Data) throws -> [String: Any] {
        guard let fields = try JSONSerialization.jsonObject(with: result) as? [String: Any],
              let messages = fields["messages"] as? [[String: Any]] else { throw LiveQueryError.decoding }
        for message in messages {
            guard let id = message["message_id"] as? String, let digest = message["digest"] as? String
            else { throw LiveQueryError.decoding }
            rows[id + ":" + digest] = try JSONSerialization.data(withJSONObject: message)
        }
        return fields
    }

    /// The messages of the newest result that this phone has yet to read.
    var missing: [String] {
        (waiting?.names ?? []).filter { rows[$0] == nil }
    }

    /// Whether reading the whole page beats reading the missing messages one by one.
    var lacksMostOfPage: Bool {
        missing.count * 2 >= (waiting?.names.count ?? 0)
    }

    /// The newest result as a whole page, once every message in it is here. Each result gives
    /// one page. Messages that left the page are let go.
    mutating func takePage() -> Data? {
        guard let (names, hasMore) = waiting, missing.isEmpty else { return nil }
        waiting = nil
        let page = names.compactMap { rows[$0] }
        rows = Dictionary(zip(names, page), uniquingKeysWith: { _, latest in latest })
        var json = Data(#"{"has_more":\#(hasMore),"messages":["#.utf8)
        for (index, row) in page.enumerated() {
            if index > 0 { json.append(contentsOf: ",".utf8) }
            json.append(row)
        }
        json.append(contentsOf: "]}".utf8)
        return json
    }
}

nonisolated extension Error {
    /// A server without `p_newest` and `p_message_ids`, such as one that was rolled back, refused them.
    var isRefusalOfChatWindow: Bool {
        guard case let .server(code: nil, message)? = self as? PaeoniaConvexError else { return false }
        return message.contains("ArgumentValidationError")
    }

    /// The hosted server hides its errors from clients. It says only "Server Error", for a refusal
    /// as well as for a timeout.
    var isUnexplainedServerError: Bool {
        guard case let .server(code: nil, message)? = self as? PaeoniaConvexError else { return false }
        return message.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("Server Error")
    }
}

/// Delivers a chat's newest page whole, while only its changes cross the network.
///
/// When the server refuses that, also in the middle of an open chat, the chat follows the whole page
/// as earlier versions of the app do, for as long as this subscription lasts. Every server answers
/// that query, so a rollback costs two refused calls at most and no messages. An error that explains
/// nothing counts as a refusal only when it comes twice in a row, or one moment of overload would
/// move every open chat to the query that costs the server the most.
nonisolated struct ThreadChatLiveWindowTransport: LiveQueryTransport {
    private typealias Events = AsyncThrowingStream<Event, any Error>

    private enum Event {
        case live(LiveTransportEvent)
        case read(Data)
        case pauseEnded(UUID)
    }

    enum Reading {
        case idle
        case inFlight(Task<Void, Never>)
        /// The last read brought nothing new. It is tried again after a pause, or at the next result.
        case resting(Task<Void, Never>, pause: UUID)

        func cancel() {
            switch self {
            case .idle: break
            case let .inFlight(task), let .resting(task, _): task.cancel()
            }
        }
    }

    struct State {
        var window: ThreadChatLiveWindow
        var reading = Reading.idle
        /// What the last read asked for.
        var asked: [String] = []
        private var fruitlessReads = 0

        init(window: ThreadChatLiveWindow = ThreadChatLiveWindow()) {
            self.window = window
        }

        /// A read in flight is left to finish, so messages that keep arriving on a slow network
        /// cannot hold it back.
        var namesToRead: [String]? {
            guard case .idle = reading, !window.missing.isEmpty else { return nil }
            return window.missing
        }

        mutating func receive(_ result: Data) throws {
            try window.receive(result)
            guard case .resting = reading else { return }
            reading.cancel()
            reading = .idle
        }

        /// A pause can end just as a result starts the next read, so only the pause that still rests counts.
        mutating func endPause(_ ended: UUID) {
            guard case let .resting(_, pause) = reading, pause == ended else { return }
            reading = .idle
        }

        mutating func keep(_ result: Data, pause: (_ id: UUID, _ attempt: Int) -> Task<Void, Never>) throws {
            try window.keep(result)
            // A message that changed since the result was sent comes back under another name, and
            // the next result has that name.
            if window.missing == asked {
                let id = UUID()
                reading = .resting(pause(id, fruitlessReads), pause: id)
                fruitlessReads += 1
            } else {
                reading = .idle
                fruitlessReads = 0
            }
        }
    }

    let base: any LiveQueryTransport
    var backoff = LiveBackoff.standard

    func updates(path: String, args: [String: String]) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        updates(path: path, args: args, isCurrent: { true })
    }

    func updates(
        path: String, args: [String: String], isCurrent: @escaping @Sendable () -> Bool
    ) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            let task = Task {
                do {
                    do {
                        try await followPatiently(path: path, args: args, isCurrent: isCurrent) {
                            continuation.yield($0)
                        }
                    } catch where error.isRefusalOfChatWindow || error.isUnexplainedServerError {
                        for try await event in base.updates(path: path, args: args, isCurrent: isCurrent) {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Starts again after an error that explains nothing, and throws the second one in a row. A page
    /// in between ends the row. The messages already here are kept.
    private func followPatiently(
        path: String, args: [String: String], isCurrent: @escaping @Sendable () -> Bool,
        deliver: (LiveTransportEvent) -> Void
    ) async throws {
        var window = ThreadChatLiveWindow()
        var hasFailed = false
        while true {
            do {
                return try await follow(path: path, args: args, isCurrent: isCurrent, window: &window) { event in
                    if case .value = event { hasFailed = false }
                    deliver(event)
                }
            } catch where error.isUnexplainedServerError && !hasFailed {
                hasFailed = true
                try await Task.sleep(for: delay(forAttempt: 0))
            }
        }
    }

    private func follow(
        path: String, args: [String: String], isCurrent: @escaping @Sendable () -> Bool,
        window: inout ThreadChatLiveWindow, deliver: (LiveTransportEvent) -> Void
    ) async throws {
        // Ends or fails with the live query, and with a read that ends without a result.
        let (events, sink) = Events.makeStream()
        let live = subscribe(path: path, args: args, isCurrent: isCurrent, sink)
        var state = State(window: window)
        defer {
            live.cancel()
            state.reading.cancel()
            window = state.window
        }
        for try await event in events {
            switch event {
            case .live(.interrupted): deliver(.interrupted)
            case let .live(.value(result)): try state.receive(result)
            case let .read(result): try state.keep(result) { pause($0, attempt: $1, sink) }
            case let .pauseEnded(id): state.endPause(id)
            }
            if let page = state.window.takePage() {
                deliver(.value(page))
            } else if let names = state.namesToRead {
                state.asked = names
                let asking = try readArguments(names, wholePage: state.window.lacksMostOfPage, args: args)
                state.reading = .inFlight(read(path: path, args: asking, isCurrent: isCurrent, sink))
            }
        }
    }

    private func subscribe(
        path: String, args: [String: String], isCurrent: @escaping @Sendable () -> Bool,
        _ sink: Events.Continuation
    ) -> Task<Void, Never> {
        Task {
            let args = args.merging(["p_newest": String(ThreadChatLiveWindow.newestCount)]) { $1 }
            do {
                for try await event in base.updates(path: path, args: args, isCurrent: isCurrent) {
                    sink.yield(.live(event))
                }
                sink.finish()
            } catch {
                sink.finish(throwing: error)
            }
        }
    }

    private func readArguments(
        _ names: [String], wholePage: Bool, args: [String: String]
    ) throws -> [String: String] {
        var args = args
        if wholePage, let limit = args["p_limit"] {
            args["p_newest"] = limit
        } else {
            let ids = names.map { String($0.prefix { $0 != ":" }) }
            args["p_message_ids"] = String(data: try JSONEncoder().encode(ids), encoding: .utf8)
        }
        return args
    }

    private func read(
        path: String, args: [String: String], isCurrent: @escaping @Sendable () -> Bool,
        _ sink: Events.Continuation
    ) -> Task<Void, Never> {
        Task {
            do {
                for try await event in base.updates(path: path, args: args, isCurrent: isCurrent) {
                    guard case let .value(result) = event else { continue }
                    sink.yield(.read(result))
                    return
                }
                if !Task.isCancelled { sink.finish() }
            } catch {
                if !Task.isCancelled { sink.finish(throwing: error) }
            }
        }
    }

    private func pause(_ id: UUID, attempt: Int, _ sink: Events.Continuation) -> Task<Void, Never> {
        Task {
            try? await Task.sleep(for: delay(forAttempt: attempt))
            if !Task.isCancelled { sink.yield(.pauseEnded(id)) }
        }
    }

    /// Spread out, so that phones that failed together don't all ask again together.
    private func delay(forAttempt attempt: Int) -> Duration {
        backoff.delay(forAttempt: attempt) * Double.random(in: 0.5...1.5)
    }
}
