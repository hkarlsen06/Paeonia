import Foundation
import os
import Synchronization

/// The server, or a time limit in front of it, ended an upload that was still sending. The next try starts over, so
/// a few of these end the write (`PendingSyncOperationRetryPolicy.maximumTimeouts`).
nonisolated struct UploadCutShort: Error {
    /// The file broke off so often that another try would only use up mobile data.
    var isLast = false
}

/// One try to upload one sealed file. iOS keeps it with the transfer, so it holds nothing private.
nonisolated struct UploadTicket: Codable, Hashable, Sendable {
    let owner: UUID
    /// The queued write that waits for the file.
    let operation: UUID
    let asset: UUID
    /// Of the sealed file. A file that is sealed again after a key change is a different one.
    let sha256: String
    var attempt = UUID()
}

nonisolated enum UploadOutcome: Codable, Equatable, Sendable {
    case stored(String)
    case refused(status: Int, body: String)
    /// No answer came. The number is a `URLError.Code`.
    case lost(Int)

    var isStored: Bool {
        if case .stored = self { true } else { false }
    }
}

/// Sends sealed files while the app is paused or closed.
nonisolated protocol UploadCarrying: Sendable {
    /// Tells `ended` about every transfer that ends, except the ones it was asked to cancel, and how many bytes
    /// it sent. iOS starts a file over by itself when the connection breaks off, so that can be more than the file.
    ///
    /// Before it ends one that iOS doesn't get on with, it tells `stoodStill` the address that one had. False means
    /// that no new one could start, so the old one stays.
    func connect(
        _ ended: @escaping @Sendable (UploadTicket, UploadOutcome, Int64) -> Void,
        stoodStill: @escaping @Sendable (UploadTicket, URL) -> Bool
    )
    func begin(_ file: URL, to address: URL, ticket: UploadTicket)
    /// Some files go only as long as the app is awake.
    var isHurrying: Bool { get }
    /// The ones of `tickets` that are still on their way, after telling about those that ended while the app was
    /// closed.
    func underway(of tickets: Set<UploadTicket>) async -> Set<UploadTicket>
    func cancel(_ operations: Set<UUID>) async
    /// Only these, and more of the same write may come.
    func stop(_ tickets: Set<UploadTicket>) async
    func receive(_ session: String) async
    /// Nothing more comes for this write.
    func release(_ operation: UUID)
}

/// Which files of the outbox are on their way, and how each ended.
///
/// The outcome lies in a note beside the sealed file until its write has used it. So a write goes on where it was when
/// iOS closed the app, and a file that was sealed again or deleted takes its note with it.
nonisolated final class UploadTransfers: Sendable {
    static let shared = UploadTransfers(
        directory: EncryptedMediaUploadStore.applicationDirectory, carrier: BackgroundUploadSessions()
    )

    struct Errand: UploadErrand {
        let transfers: UploadTransfers
        let owner: UUID
        let operation: UUID
        fileprivate let era: Int

        init(_ transfers: UploadTransfers, owner: UUID, operation: UUID) {
            self.transfers = transfers
            self.owner = owner
            self.operation = operation
            era = transfers.state.withLock(\.era)
        }

        func standing(of file: EncryptedMediaUploadStore.Prepared) -> UploadStanding {
            transfers.standing(of: file, for: self)
        }

        func begin(_ file: EncryptedMediaUploadStore.Prepared, reservation: MediaUploadReservation) throws -> Bool {
            try transfers.begin(file, reservation: reservation, for: self)
        }

        func finalized(_ file: EncryptedMediaUploadStore.Prepared) {
            transfers.finalized(file, for: self)
        }

        func forget(_ file: EncryptedMediaUploadStore.Prepared) {
            transfers.forget(file, for: self)
        }

        func hasArrived(_ asset: UUID) -> Bool {
            transfers.hasArrived(asset, owner: owner)
        }

        /// With nothing on its way, one more always goes. The end of something is what starts the next run.
        func hasRoom(afterCut: Bool, besides starting: Int) -> Bool {
            starting == 0 && transfers.operationsUnderway(owner: owner).isEmpty
                || transfers.hasRoom(owner: owner, below: afterCut ? 5_000_000 : 60_000_000, besides: starting)
        }
    }

    private struct Note: Codable {
        var ticket: UploadTicket
        var startedAt: Date
        /// When the server gave the address, if a transfer before this one had it already.
        var addressedAt: Date?
        let size: Int64
        /// Over every try to send this file, for its data limit.
        var sent: Int64
        var endedAt: Date?
        var outcome: UploadOutcome?
        var finalizedAt: Date?
        /// How many times the server stopped this file because it took too long.
        var cuts: Int?

        /// Three times the file, and never so little that a photo stops on a train.
        var isSpent: Bool { sent >= max(3 * size, 50_000_000) }

        /// It doesn't get through, and the person has to know.
        var isHopeless: Bool { isSpent || PendingSyncOperationRetryPolicy().hasTimedOutTooOften(cuts ?? 0) }

        /// The server has the file, and no message uses it yet. After an hour the server has let go of its place.
        func waitsForItsMessage(at now: Date) -> Bool {
            outcome?.isStored == true && finalizedAt == nil
                && now.timeIntervalSince(endedAt ?? startedAt) < 60 * 60
        }

        func isForSameFile(as other: UploadTicket) -> Bool {
            ticket.operation == other.operation && ticket.sha256 == other.sha256
        }
    }

    private struct State {
        var live: [UUID: UploadTicket] = [:]
        var reservations: [UUID: MediaUploadReservation] = [:]
        var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]
        var endings = 0
        var waiting: Set<UUID> = []
        var restoring: Task<Void, Never>?
        /// Moves on when everything stops, so a send that started before can't begin a transfer after.
        var era = 0
    }

    /// An upload address lasts an hour.
    private static let addressLifetime: TimeInterval = 50 * 60
    /// A refusal this soon says that the server is unwell, not that the file took too long.
    private static let shortestCut: TimeInterval = 60
    /// The server keeps a file that nothing uses for a week. This long the phone doesn't ask again.
    private static let finalizedLifetime: TimeInterval = 24 * 60 * 60
    private static let logger = Logger(subsystem: "no.paeonia.app", category: "Sync")

    private let directory: URL
    private let carrier: any UploadCarrying
    private let now: @Sendable () -> Date
    private let state = Mutex(State())

    init(directory: URL, carrier: any UploadCarrying, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.carrier = carrier
        self.now = now
        carrier.connect { [weak self] in
            self?.ended($0, $1, sent: $2)
        } stoodStill: { [weak self] in
            self?.startOver($0, at: $1) ?? true
        }
    }

    // MARK: - For a send

    private func standing(of file: EncryptedMediaUploadStore.Prepared, for errand: Errand) -> UploadStanding {
        let asset = file.reference.item.id
        return state.withLock { state in
            guard let note = read(asset: asset, owner: errand.owner) else { return .none }
            guard note.ticket.sha256 == file.reference.sha256, note.ticket.operation == errand.operation else {
                remove(asset: asset, owner: errand.owner)
                return .none
            }
            guard let outcome = note.outcome else {
                return state.live[asset] == note.ticket ? .underway : .none
            }
            if case let .stored(id) = outcome {
                if let date = note.finalizedAt {
                    if now().timeIntervalSince(date) < Self.finalizedLifetime { return .finalized }
                    // The server says whether it still has the file when it is asked for a place.
                    remove(asset: asset, owner: errand.owner)
                    return .none
                }
                return .stored(id: id, reservation: state.reservations[asset])
            }
            // The files of one message go together, so a slow connection that cuts off all of them is one failure.
            if forgetFailures(of: errand).contains(where: \.isHopeless) {
                return .failed(UploadCutShort(isLast: true))
            }
            return failure(outcome, of: note).map(UploadStanding.failed) ?? .none
        }
    }

    /// Hands the file to iOS. The note is there first, so a transfer never runs without one.
    private func begin(
        _ file: EncryptedMediaUploadStore.Prepared, reservation: MediaUploadReservation, for errand: Errand
    ) throws -> Bool {
        let ticket = UploadTicket(
            owner: errand.owner, operation: errand.operation, asset: file.reference.item.id,
            sha256: file.reference.sha256
        )
        let address = try reservation.requireUploadURL()
        let hasStarted = try state.withLock { state -> Bool? in
            guard state.era == errand.era, !Task.isCancelled else { throw CancellationError() }
            let earlier = read(asset: ticket.asset, owner: ticket.owner).flatMap { note in
                note.ticket.sha256 == ticket.sha256 && note.ticket.operation == ticket.operation ? note : nil
            }
            // A quick reply runs a queue of its own beside the app's, and both can get here with the same file.
            if let earlier, state.live[ticket.asset] == earlier.ticket { return true }
            if earlier?.outcome?.isStored == true { return false }
            try write(Note(
                ticket: ticket, startedAt: now(), size: Int64(file.reference.byteSize), sent: earlier?.sent ?? 0,
                cuts: earlier?.cuts
            ))
            state.live[ticket.asset] = ticket
            state.reservations[ticket.asset] = reservation
            carrier.begin(file.url, to: address, ticket: ticket)
            return nil
        }
        if let hasStarted { return hasStarted }
        Self.logger.notice("Upload started: \(file.reference.byteSize, privacy: .public) bytes")
        return true
    }

    private func finalized(_ file: EncryptedMediaUploadStore.Prepared, for errand: Errand) {
        let ticket = UploadTicket(
            owner: errand.owner, operation: errand.operation, asset: file.reference.item.id,
            sha256: file.reference.sha256
        )
        state.withLock { _ in
            // An earlier version sent it, or its note is gone.
            var note = read(asset: ticket.asset, owner: ticket.owner)
                ?? Note(ticket: ticket, startedAt: now(), size: Int64(file.reference.byteSize), sent: 0)
            guard note.isForSameFile(as: ticket) else { return }
            if note.outcome?.isStored != true { note.outcome = .stored("") }
            note.finalizedAt = now()
            // Without the date the file only keeps taking room.
            try? write(note)
        }
    }

    private func forget(_ file: EncryptedMediaUploadStore.Prepared, for errand: Errand) {
        state.withLock { state in
            state.reservations[file.reference.item.id] = nil
            remove(asset: file.reference.item.id, owner: errand.owner)
        }
    }

    private func hasArrived(_ asset: UUID, owner: UUID) -> Bool {
        state.withLock { _ in read(asset: asset, owner: owner)?.outcome?.isStored == true }
    }

    // MARK: - For the queue

    func isUnderway(_ operation: UUID) -> Bool {
        state.withLock { state in state.live.values.contains { $0.operation == operation } }
    }

    /// Whether a later message may start its files too. The server holds at most 100 files that no message has yet,
    /// and it ends an upload after 15 minutes, which long films that share a slow connection don't make.
    func hasRoom(owner: UUID, below limit: Int64 = 60_000_000, besides starting: Int = 0) -> Bool {
        let (notes, live) = state.withLock { state in (notes(owner: owner), state.live) }
        let underway = notes.filter { live[$0.ticket.asset] == $0.ticket }
        let now = now()
        return starting + underway.count + notes.count(where: { $0.waitsForItsMessage(at: now) }) < 50
            && underway.map(\.size).reduce(0, +) < limit
    }

    /// Grows with every element of `ends`.
    var endings: Int { state.withLock(\.endings) }

    /// The writes that the queue's last run held back, for their own files or for an earlier write. What ends the
    /// wait starts the next run, and a retry date that has passed would only start empty ones until then.
    var waiting: Set<UUID> {
        get { state.withLock(\.waiting) }
        set { state.withLock { $0.waiting = newValue } }
    }

    /// Whether staying awake helps.
    var isHurrying: Bool { carrier.isHurrying }

    func operationsUnderway(owner: UUID) -> Set<UUID> {
        state.withLock { state in Set(state.live.values.lazy.filter { $0.owner == owner }.map(\.operation)) }
    }

    /// One element for each time a transfer ended, or fewer when the reader is busy. Finishes after `limit`.
    func ends(for limit: Duration? = nil) -> AsyncStream<Void> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            state.withLock { $0.listeners[id] = continuation }
            let timer = limit.map { limit in
                Task {
                    try? await Task.sleep(for: limit)
                    continuation.finish()
                }
            }
            continuation.onTermination = { [weak self] _ in
                timer?.cancel()
                _ = self?.state.withLock { $0.listeners.removeValue(forKey: id) }
            }
        }
    }

    /// Finds the transfers that an earlier launch started. The queue waits for this, so it neither sends a file twice
    /// nor waits for one that is gone.
    func restore() async {
        let task = state.withLock { state in
            if let task = state.restoring { return task }
            let task = Task { await reconnect() }
            state.restoring = task
            return task
        }
        await task.value
    }

    /// iOS started or woke the app for the session with this name. Returns when it has told everything.
    func receive(_ session: String) async {
        await carrier.receive(session)
        await restore()
    }

    /// Stops the uploads of these writes. A write that still waits starts over when it goes again.
    func cancel(_ operations: Set<UUID>) async {
        let stopped = state.withLock { state in
            let tickets = state.live.values.filter { operations.contains($0.operation) }
            for ticket in tickets {
                state.live[ticket.asset] = nil
                state.reservations[ticket.asset] = nil
                remove(asset: ticket.asset, owner: ticket.owner)
            }
            return tickets.count
        }
        if stopped > 0 { Self.logger.notice("Uploads stopped: \(stopped, privacy: .public)") }
        await carrier.cancel(operations)
        announce()
    }

    /// Stops the files of a write that it doesn't need any more. The others go on.
    func stop(_ operation: UUID, besides needed: Set<UUID>) async {
        let tickets = state.withLock { state in
            let tickets = state.live.values.filter { $0.operation == operation && !needed.contains($0.asset) }
            for ticket in tickets {
                state.live[ticket.asset] = nil
                state.reservations[ticket.asset] = nil
                remove(asset: ticket.asset, owner: ticket.owner)
            }
            return Set(tickets)
        }
        guard !tickets.isEmpty else { return }
        Self.logger.notice("Uploads not needed any more: \(tickets.count, privacy: .public)")
        await carrier.stop(tickets)
    }

    /// Stops everything, also what an earlier launch started, before a purge deletes the files.
    func cancelAll() async {
        let tickets = state.withLock { state in
            state.era += 1
            let tickets = Set(state.live.values).union(notes().map(\.ticket))
            state.live = [:]
            state.reservations = [:]
            return tickets
        }
        await carrier.cancel(Set(tickets.map(\.operation)))
        // If the app closes before iOS has stopped them, the notes tell the next launch what to stop. A purge that
        // stops waiting (`OutgoingFiles`) deletes the notes too, and then what iOS still sends belongs to no write.
        for ticket in tickets { remove(asset: ticket.asset, owner: ticket.owner) }
        announce()
    }

    /// The write is over.
    func release(_ operation: UUID) {
        guard !isUnderway(operation) else { return }
        carrier.release(operation)
    }
}

// MARK: - Notes

nonisolated extension UploadTransfers {
    /// Gives iOS the file again before the old transfer ends, so there is always one, also when the person locks the
    /// phone right after. The address still works, so this needs no answer from the server and uses up no new one.
    /// If it has run out, the server says so when there is a connection, and the queue asks for another.
    ///
    /// Returns whether the old one can end. A file that has used up its data ends with it. When the note can't be
    /// saved, as on a full phone, iOS keeps the one it has.
    private func startOver(_ ticket: UploadTicket, at address: URL) -> Bool {
        let (isReplaced, isOver) = state.withLock { state in
            guard state.live[ticket.asset] == ticket, var note = read(asset: ticket.asset, owner: ticket.owner),
                  note.ticket == ticket, note.outcome == nil, !note.isSpent else { return (false, true) }
            note.ticket.attempt = UUID()
            note.addressedAt = note.addressedAt ?? note.startedAt
            note.startedAt = now()
            guard (try? write(note)) != nil else { return (false, false) }
            state.live[ticket.asset] = note.ticket
            let folder = EncryptedMediaUploadStore.folder(in: directory, owner: ticket.owner, id: ticket.asset)
            carrier.begin(folder.appending(path: "ciphertext"), to: address, ticket: note.ticket)
            return (true, true)
        }
        Self.logger.notice("Upload stood still, new transfer: \(isReplaced, privacy: .public)")
        return isOver
    }

    private func ended(_ ticket: UploadTicket, _ outcome: UploadOutcome, sent: Int64) {
        let seconds: TimeInterval? = state.withLock { state in
            guard var note = read(asset: ticket.asset, owner: ticket.owner), note.isForSameFile(as: ticket) else {
                // One whose file is gone has nothing to tell.
                if state.live[ticket.asset] == ticket { state.live[ticket.asset] = nil }
                return nil
            }
            // A file that arrived has arrived, also when a new transfer had taken over or failed, or `reconnect` had
            // given it up for lost. The first one to get there is the one the message uses.
            let isNews = outcome.isStored
                ? note.outcome?.isStored != true : note.outcome == nil && note.ticket == ticket
            guard isNews else {
                if state.live[ticket.asset] == ticket { state.live[ticket.asset] = nil }
                // What a transfer from before a new one sent still counts toward the limit.
                if note.ticket != ticket {
                    note.sent += sent
                    try? write(note)
                }
                return nil
            }
            let end = now()
            note.endedAt = end
            note.outcome = outcome
            note.sent += sent
            // A note that can't be saved leaves the file as never sent, and it goes again.
            if (try? write(note)) == nil { remove(asset: ticket.asset, owner: ticket.owner) }
            state.live[ticket.asset] = nil
            return end.timeIntervalSince(note.startedAt)
        }
        if let seconds {
            Self.logger.notice("""
                Upload ended after \(seconds, format: .fixed(precision: 1), privacy: .public) s: \
                \(outcome.logDescription, privacy: .public), \(sent, privacy: .public) bytes sent
                """)
        }
        announce()
    }

    private func reconnect() async {
        let open = notes().filter { $0.outcome == nil }
        guard !open.isEmpty else { return }
        let started = state.withLock { Set($0.live.values) }
        let found = await carrier.underway(of: Set(open.map(\.ticket)))
        let lost = state.withLock { state in
            for note in open where found.contains(note.ticket) && state.live[note.ticket.asset] == nil {
                guard read(asset: note.ticket.asset, owner: note.ticket.owner)?.outcome == nil else { continue }
                state.live[note.ticket.asset] = note.ticket
            }
            return open.map(\.ticket).filter { !found.contains($0) && !started.contains($0) }
        }
        // iOS forgets a transfer when the person swipes the app away. `ended` ignores one that already told.
        for ticket in lost { ended(ticket, .lost(URLError.Code.cancelled.rawValue), sent: 0) }
        Self.logger.notice("""
            Uploads from an earlier launch: \(found.count, privacy: .public) on their way, \
            \(lost.count, privacy: .public) gone
            """)
    }

    /// What to tell the queue, or nil when the file simply goes again.
    private func failure(_ outcome: UploadOutcome, of note: Note) -> (any Error)? {
        let end = note.endedAt ?? now()
        let lasted = end.timeIntervalSince(note.startedAt)
        switch outcome {
        case .stored:
            return nil
        case let .refused(status, body):
            // The address runs out while the file waits for a connection. That is nobody's failed try.
            let age = end.timeIntervalSince(note.addressedAt ?? note.startedAt)
            if (400..<404).contains(status), age > Self.addressLifetime { return nil }
            if lasted >= Self.shortestCut, status == 408 || status >= 500 { return UploadCutShort() }
            return PaeoniaConvexError.http(status: status, body: body)
        case let .lost(code):
            // The person swiped the app away, or iOS did. One that ends at once would loop.
            if code == URLError.Code.cancelled.rawValue, lasted > 2 { return nil }
            return URLError(code == URLError.Code.cancelled.rawValue ? .networkConnectionLost : .init(rawValue: code))
        }
    }

    /// The files go again, and what they sent and how often they were cut still counts. When the person tries a
    /// hopeless one again, it counts anew. Returns the ones that failed.
    private func forgetFailures(of errand: Errand) -> [Note] {
        notes(owner: errand.owner).compactMap { note in
            guard note.ticket.operation == errand.operation, let outcome = note.outcome, !outcome.isStored else {
                return nil
            }
            var failed = note
            if failure(outcome, of: note) is UploadCutShort { failed.cuts = (note.cuts ?? 0) + 1 }
            var next = failed
            next.outcome = nil
            next.endedAt = nil
            if failed.isHopeless { (next.sent, next.cuts) = (0, nil) }
            if (try? write(next)) == nil { remove(asset: note.ticket.asset, owner: note.ticket.owner) }
            return failed
        }
    }

    private func announce() {
        let listeners = state.withLock { state in
            state.endings += 1
            return Array(state.listeners.values)
        }
        for listener in listeners { listener.yield(()) }
    }

    private func notes(owner: UUID? = nil) -> [Note] {
        let manager = FileManager.default
        let owners = if let owner {
            [directory.appending(path: owner.encryptionID, directoryHint: .isDirectory)]
        } else {
            (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        }
        return owners.flatMap { (try? manager.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .compactMap { read($0.appending(path: "transfer")) }
    }

    private func read(asset: UUID, owner: UUID) -> Note? {
        read(location(asset: asset, owner: owner))
    }

    private func read(_ url: URL) -> Note? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Note.self, from: $0) }
    }

    /// Fails when the sealed file's folder is gone, as after a purge.
    private func write(_ note: Note) throws {
        try JSONEncoder().encode(note).write(
            to: location(asset: note.ticket.asset, owner: note.ticket.owner),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    private func remove(asset: UUID, owner: UUID) {
        try? FileManager.default.removeItem(at: location(asset: asset, owner: owner))
    }

    private func location(asset: UUID, owner: UUID) -> URL {
        EncryptedMediaUploadStore.folder(in: directory, owner: owner, id: asset).appending(path: "transfer")
    }
}

private nonisolated extension UploadOutcome {
    var logDescription: String {
        switch self {
        case .stored: "stored"
        case let .refused(status, _): "refused \(status)"
        case let .lost(code): "lost \(code)"
        }
    }
}
