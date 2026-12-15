import Foundation

/// How a live feed that pages by when a row last changed (`updated_at`, then the row's id) gets
/// every row, including a write that committed late. A row's `updated_at` is when its write
/// started, since a Convex function reads one clock for its whole run, so a slow write can commit
/// after a quicker one that started later. A feed that took the quicker row and moved its cursor
/// past it would never see the slow one, not even after a relaunch, because the cursor is stored.
///
/// A feed walks its pages: while a result has rows it reads again from the last of them. Only an
/// empty result ends the walk, because a server page can end early (`memories:get_memories` stops
/// at a photo count), so a short page says nothing. The feed then listens on that last, empty
/// subscription, which sends only rows that change after it. A walk that moved on from where it
/// started leaves rows behind that no subscription watches, and a late write can still land among
/// them. `window` after the phone first had the cursor's row, every write that started before it
/// has committed, and the feed walks that stretch once more. Every result replaces what the phone
/// has, so a row read twice changes nothing.
///
/// A stretch waiting for that second read is not stored, so a start reads from twice `window`
/// before the stored cursor. A late write started less than `window` before the phone read past
/// it, and the phone walks it again within `window` of that read. Every cursor the feed stores
/// before then changed less than twice `window` after the late write started.
nonisolated enum LiveFeedOverlap {
    /// How far back a feed reads again. Convex stops a query or mutation after about a second of
    /// running code, and a write can also wait its turn for the database, so ten seconds covers a
    /// slow write with room to spare. The self-hosted server's limit is not verified.
    static let window: TimeInterval = 10

    /// The id a cursor `window` earlier names, which sorts before every real row's id.
    static let lowestID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    /// What a feed's `apply` did with one result.
    enum Applied<Cursor: Sendable>: Sendable {
        /// Saved. `last` is the cursor after the result's last row, nil when it had none.
        case saved(last: Cursor?)
        /// Not saved. Subscribe again from the same place.
        case retry
        /// The task was cancelled, a purge ran, or access is gone.
        case stop
    }

    /// Where a feed is in its pages. `Pager.follow` hands it each result and each wake-up and
    /// does what it returns.
    struct Walk<Cursor: Sendable>: Sendable {
        enum Action {
            /// Subscribe from this cursor, nil for the start of the feed.
            case read(from: Cursor?)
            /// Keep the subscription that is open.
            case listen
        }

        /// Rows from `from` up to where the feed listens, which the feed read before every write
        /// among them could commit and which no subscription watches now.
        struct Unsettled: Sendable {
            let from: Cursor?
            let readAgainAt: ContinuousClock.Instant
        }

        private enum Phase: Sendable {
            /// Reading page after page. `since` is where the rows begin that this walk leaves behind.
            case walking(since: Cursor?)
            case listening
        }

        private let pager: Pager<Cursor>
        private let readAgainAfter: Duration
        /// The last row the phone applied. Only ever moves forward.
        private(set) var cursor: Cursor?
        /// When the phone first had the cursor's row. Every write that started before that row has
        /// committed `window` later.
        private var cursorSeenAt: ContinuousClock.Instant?
        /// Where the open subscription starts.
        private(set) var reading: Cursor?
        /// The earliest rows still owed a second read. Only a wake-up shrinks it or moves its time.
        private(set) var unsettled: Unsettled?
        private var phase: Phase

        init(pager: Pager<Cursor>, from start: Cursor?, readAgainAfter: Duration = .seconds(window)) {
            self.pager = pager
            self.readAgainAfter = readAgainAfter
            cursor = start
            reading = start.map { pager.rereadingWindow(pager.rereadingWindow($0)) }
            phase = .walking(since: reading)
        }

        var isListening: Bool {
            if case .listening = phase { true } else { false }
        }

        /// Whether a result ending at `last` moves the cursor forward, so the feed stores it.
        func moves(to last: Cursor) -> Bool {
            isBefore(cursor, last)
        }

        /// What to do after a result whose last row is `last`, nil when it had none.
        mutating func page(last: Cursor?, now: ContinuousClock.Instant) -> Action {
            if let last {
                if isBefore(cursor, last) {
                    cursor = last
                    cursorSeenAt = now
                }
                if case .listening = phase { phase = .walking(since: reading) }
                reading = last
                return .read(from: last)
            }
            guard case let .walking(since) = phase else { return .listen }
            phase = .listening
            let seenAt = cursorSeenAt ?? now
            cursorSeenAt = seenAt
            // A write still running under the cursor started before the phone had the cursor's row.
            let settlesAt = seenAt + readAgainAfter
            guard now < settlesAt else { return .listen }
            // Rows older than `window` before the cursor had committed when this walk read them.
            var from = since
            if let settled = cursor.map(pager.rereadingWindow), isBefore(from, settled) { from = settled }
            guard isBefore(from, reading) else { return .listen }
            if let earlier = unsettled {
                // The earlier stretch keeps its start and its time. Its wake-up walks this stretch
                // too, and leaves behind what is still owed then.
                let start = isBefore(earlier.from, from) ? earlier.from : from
                unsettled = Unsettled(from: start, readAgainAt: earlier.readAgainAt)
            } else {
                unsettled = Unsettled(from: from, readAgainAt: settlesAt)
            }
            return .listen
        }

        /// What to do when the time to read the unsettled rows again may have come.
        mutating func wake(now: ContinuousClock.Instant) -> Action {
            guard isListening, let unsettled, now >= unsettled.readAgainAt else { return .listen }
            phase = .walking(since: unsettled.from)
            reading = unsettled.from
            self.unsettled = nil
            return .read(from: unsettled.from)
        }

        /// Whether `lhs` sorts before `rhs`. The start of the feed, and a cursor that does not read
        /// as a position, sort first.
        private func isBefore(_ lhs: Cursor?, _ rhs: Cursor?) -> Bool {
            guard let right = rhs.flatMap(pager.position) else { return false }
            guard let left = lhs.flatMap(pager.position) else { return true }
            return left < right
        }
    }

    /// How a feed orders its cursors and steps one back by `window`.
    struct Pager<Cursor: Sendable>: Sendable {
        let position: @Sendable (Cursor) -> LiveFeedPosition?
        let rereadingWindow: @Sendable (Cursor) -> Cursor

        /// Runs a feed until its task is cancelled, its subscription ends, or `apply` says stop.
        /// `subscribe` opens a subscription after a cursor, nil for the start. `apply` saves one
        /// result. `keep` stores a cursor the feed moved to, and returns false to read it again.
        func follow<Value: Sendable>(
            from start: Cursor?,
            readAgainAfter: Duration = .seconds(LiveFeedOverlap.window),
            encryption: PaeoniaEncryption = .shared,
            subscribe: (Cursor?) -> AsyncStream<LiveResult<Value>>,
            apply: (Value) async -> Applied<Cursor>,
            keep: (Cursor) async -> Bool = { _ in true }
        ) async {
            // Decoded pages can be queued during a cache write. Neither
            // those pages nor their cursors may cross a lock or key change.
            let generation = encryption.accessGeneration
            var walk = Walk(pager: self, from: start, readAgainAfter: readAgainAfter)
            var events = FeedEvents<Value>()
            defer { events.stop() }
            var action = Walk<Cursor>.Action.read(from: walk.reading)
            while !Task.isCancelled, generation == encryption.accessGeneration {
                if case let .read(from) = action { events.read(subscribe(from)) }
                if walk.isListening, let unsettled = walk.unsettled { events.wake(at: unsettled.readAgainAt) }
                guard let event = await events.next(), !Task.isCancelled,
                      generation == encryption.accessGeneration else { return }
                switch event {
                case .ended:
                    return
                case .wake:
                    action = walk.wake(now: .now)
                case let .value(value):
                    let applied = await apply(value)
                    guard !Task.isCancelled, generation == encryption.accessGeneration,
                          let next = await step(walk: &walk, after: applied, keep: keep) else { return }
                    action = next
                }
            }
        }

        /// What to do after `apply` handled a result, nil to stop.
        private func step(
            walk: inout Walk<Cursor>,
            after applied: Applied<Cursor>,
            keep: (Cursor) async -> Bool
        ) async -> Walk<Cursor>.Action? {
            switch applied {
            case .stop:
                return nil
            case .retry:
                return .read(from: walk.reading)
            case let .saved(last):
                if let last, walk.moves(to: last), !(await keep(last)) {
                    return .read(from: walk.reading)
                }
                return walk.page(last: last, now: .now)
            }
        }
    }

    /// The results of a feed's open subscription and its wake-ups, in the order they happen.
    private struct FeedEvents<Value: Sendable> {
        enum Event {
            case value(Value)
            /// The open subscription finished.
            case ended
            case wake
        }

        private enum Raw: Sendable {
            case result(subscription: Int, LiveResult<Value>)
            case ended(subscription: Int)
            case wake(ContinuousClock.Instant)
        }

        private let sink: AsyncStream<Raw>.Continuation
        private var iterator: AsyncStream<Raw>.Iterator
        private var opened = 0
        private var reader: Task<Void, Never>?
        private var alarm: (at: ContinuousClock.Instant, task: Task<Void, Never>)?

        init() {
            let (stream, sink) = AsyncStream<Raw>.makeStream()
            self.sink = sink
            iterator = stream.makeAsyncIterator()
        }

        /// Closes the open subscription and listens to `results` instead.
        mutating func read(_ results: AsyncStream<LiveResult<Value>>) {
            reader?.cancel()
            opened += 1
            let subscription = opened
            let sink = sink
            reader = Task {
                for await result in results {
                    sink.yield(.result(subscription: subscription, result))
                }
                sink.yield(.ended(subscription: subscription))
            }
        }

        /// Sends a wake-up at `at`, unless one is already set for then.
        mutating func wake(at: ContinuousClock.Instant) {
            guard alarm?.at != at else { return }
            alarm?.task.cancel()
            let sink = sink
            alarm = (at, Task {
                guard (try? await Task.sleep(until: at, clock: .continuous)) != nil else { return }
                sink.yield(.wake(at))
            })
        }

        /// The next event, nil once the task is cancelled. Results of a closed subscription and
        /// failed updates, which the live service already retries, are skipped.
        mutating func next(isolation: isolated (any Actor)? = #isolation) async -> Event? {
            while let raw = await iterator.next(isolation: isolation) {
                switch raw {
                case let .result(subscription, .value(value)) where subscription == opened:
                    return .value(value)
                case let .ended(subscription) where subscription == opened:
                    return .ended
                case let .wake(at) where at == alarm?.at:
                    alarm = nil
                    return .wake
                default:
                    continue
                }
            }
            return nil
        }

        func stop() {
            reader?.cancel()
            alarm?.task.cancel()
            sink.finish()
        }
    }

    /// `date` as an argument the server reads back as the same millisecond.
    static func timestamp(_ date: Date) -> String {
        // The client encoder rounds to the middle of the millisecond. A plain formatter can print
        // `.122` for a stored `.123`, and the server would then return the same row again.
        guard let data = try? PaeoniaConvexClient.encoder.encode(date),
              let text = try? JSONDecoder().decode(String.self, from: data)
        else {
            return date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        }
        return text
    }

    /// A server timestamp, such as `2026-11-21T12:00:00.123Z`, or nil when it is not one.
    static func date(fromServerTimestamp text: String) -> Date? {
        try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
    }
}

nonisolated extension LiveFeedOverlap.Walk.Action: Equatable where Cursor: Equatable {}

/// Where a row sits in a feed's order: its change time to the millisecond, then its id as the
/// server compares it.
nonisolated struct LiveFeedPosition: Comparable, Sendable {
    let milliseconds: Int64
    let id: String

    init(updatedAt: Date, id: String) {
        milliseconds = Int64((updatedAt.timeIntervalSince1970 * 1_000).rounded())
        self.id = id.lowercased()
    }

    init(updatedAt: Date, id: UUID) {
        self.init(updatedAt: updatedAt, id: id.uuidString)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.milliseconds, lhs.id) < (rhs.milliseconds, rhs.id)
    }
}
