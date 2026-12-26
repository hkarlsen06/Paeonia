import Foundation

/// The couple's visits and list as the server last sent them, for one signed-in person, so
/// the Us tab card and the visit screen show them offline and right after launch. It also
/// keeps this person's refused writes until they dismiss the message about them, the day the
/// "When do you meet next?" card comes back after they moved it down, the visit whose
/// countdown they moved down, and what hidden letters need (`GoodbyeNotes`).
protocol VisitsCaching: Actor {
    func state(ownerUserID: UUID) -> VisitsLocalState
    func store(_ state: VisitsLocalState, ownerUserID: UUID)
    /// Counts the times everything was removed. A change to the notes about hidden letters names the
    /// one its notes were read in.
    var purgeGeneration: Int { get }
    /// Called when the person leaves the paired state, so nothing stays on the phone.
    func clearAll()
}

/// What one person keeps about visits on this phone.
nonisolated struct VisitsLocalState: Codable, Equatable, Sendable {
    var visits = CoupleVisits()
    /// Writes the server refused for good, until the person dismisses the message about them.
    var refusals: [VisitsRefusal] = []
    var promptReturnDay: LockScreenCalendarDate?
    var movedVisitID: UUID?
    /// Nil in a file from before hidden letters.
    var goodbyeNotes: GoodbyeNotes?
    /// Rows the live feed dropped, newest last, so a write confirmed after a partner deleted
    /// the row doesn't bring it back. Only a write in flight needs them, so few are kept.
    var removedByFeed: [UUID] = []

    static let removedByFeedLimit = 200
}

extension VisitsCaching {
    /// The live feed's write. It notes the rows it drops.
    func save(_ visits: CoupleVisits, ownerUserID: UUID) {
        update(ownerUserID) { state in
            let kept = Set(visits.visits.map(\.id) + visits.items.map(\.id))
            let dropped = (state.visits.visits.map(\.id) + state.visits.items.map(\.id)).filter { !kept.contains($0) }
            let removed = state.removedByFeed.filter { !kept.contains($0) && !dropped.contains($0) } + dropped
            state.removedByFeed = Array(removed.suffix(VisitsLocalState.removedByFeedLimit))
            state.visits = visits
        }
    }

    /// A row the server confirmed after a write, applied before the live feed brings the same change.
    func confirm(_ confirmation: VisitsConfirmation, ownerUserID: UUID) {
        update(ownerUserID) { state in
            state.visits = state.visits.confirming(confirmation, removedByFeed: Set(state.removedByFeed))
        }
    }

    func recordRefusal(_ refusal: VisitsRefusal, ownerUserID: UUID) {
        update(ownerUserID) { $0.refusals.append(refusal) }
    }

    /// Forgets `shown`, once the person dismissed the message that named them.
    func removeRefusals(_ shown: [VisitsRefusal], ownerUserID: UUID) {
        update(ownerUserID) { state in
            for refusal in shown {
                if let index = state.refusals.firstIndex(of: refusal) { state.refusals.remove(at: index) }
            }
        }
    }

    func setPromptReturnDay(_ day: LockScreenCalendarDate, ownerUserID: UUID) {
        update(ownerUserID) { $0.promptReturnDay = day }
    }

    func setMovedVisitID(_ id: UUID, ownerUserID: UUID) {
        update(ownerUserID) { $0.movedVisitID = id }
    }

    /// Changes the notes as they are stored now. Does nothing when a purge ran since `generation`, so
    /// a late change brings nothing back. The partner's time zone is kept only beside a saved visit.
    func changeGoodbyeNotes(
        ownerUserID: UUID, ifGeneration generation: Int, _ change: @Sendable (inout GoodbyeNotes) -> Void
    ) {
        guard generation == purgeGeneration else { return }
        update(ownerUserID) { state in
            var notes = state.goodbyeNotes ?? GoodbyeNotes()
            change(&notes)
            if state.visits.visits.isEmpty { notes.partnerZoneID = nil }
            state.goodbyeNotes = notes
        }
    }

    private func update(_ ownerUserID: UUID, _ change: (inout VisitsLocalState) -> Void) {
        var state = state(ownerUserID: ownerUserID)
        change(&state)
        store(state, ownerUserID: ownerUserID)
    }
}

actor FileVisitsCache: VisitsCaching {
    static let shared = FileVisitsCache()

    /// Bump when a stored type gains a required field. A file with another version reads as empty.
    private static let schemaVersion = 3
    private static let writes = CacheWrites()

    private let directoryURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var cachedStates: [UUID: VisitsLocalState] = [:]
    private var version = CacheVersion(FileVisitsCache.writes)
    private(set) var purgeGeneration = 0

    init(directoryURL: URL = FileVisitsCache.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
    }

    private func syncCacheVersion() {
        if version.missedWrites() { cachedStates.removeAll() }
    }

    private func finishMutation(keepOwnCache: () -> Void) {
        if version.addWrite() { cachedStates.removeAll() } else { keepOwnCache() }
    }

    nonisolated static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VisitsCache", isDirectory: true)
    }

    func state(ownerUserID: UUID) -> VisitsLocalState {
        savedState(ownerUserID: ownerUserID) ?? VisitsLocalState()
    }

    /// Nil when this phone has nothing saved or can't read it, so nobody takes that for an empty list.
    func savedState(ownerUserID: UUID) -> VisitsLocalState? {
        syncCacheVersion()
        if let cached = cachedStates[ownerUserID] {
            return cached
        }
        guard let data = try? Data(contentsOf: fileURL(for: ownerUserID)),
              let envelope = try? decoder.decode(Envelope.self, from: data),
              envelope.schemaVersion == Self.schemaVersion,
              envelope.ownerUserID == ownerUserID
        else {
            return nil
        }
        cachedStates[ownerUserID] = envelope.state
        return envelope.state
    }

    func store(_ state: VisitsLocalState, ownerUserID: UUID) {
        syncCacheVersion()
        let envelope = Envelope(schemaVersion: Self.schemaVersion, ownerUserID: ownerUserID, state: state)
        guard let data = try? encoder.encode(envelope) else { return }
        try? AppStoragePrivacy.write(data, to: fileURL(for: ownerUserID))
        finishMutation {
            cachedStates[ownerUserID] = state
        }
    }

    func clearAll() {
        purgeGeneration += 1
        syncCacheVersion()
        if FileManager.default.fileExists(atPath: directoryURL.path) {
            try? FileManager.default.removeItem(at: directoryURL)
        }
        finishMutation {
            cachedStates.removeAll()
        }
    }

    private func fileURL(for ownerUserID: UUID) -> URL {
        directoryURL.appendingPathComponent(ownerUserID.uuidString.lowercased() + ".json", isDirectory: false)
    }

    private struct Envelope: Codable {
        let schemaVersion: Int
        let ownerUserID: UUID
        let state: VisitsLocalState
    }
}

/// A cache that lives in memory, for the developer scenarios and tests.
actor InMemoryVisitsCache: VisitsCaching {
    private var stored: [UUID: VisitsLocalState]
    private(set) var purgeGeneration = 0

    init(_ state: VisitsLocalState = VisitsLocalState(), ownerUserID: UUID? = nil) {
        stored = ownerUserID.map { [$0: state] } ?? [:]
    }

    func state(ownerUserID: UUID) -> VisitsLocalState {
        stored[ownerUserID] ?? VisitsLocalState()
    }

    func store(_ state: VisitsLocalState, ownerUserID: UUID) {
        stored[ownerUserID] = state
    }

    func clearAll() {
        purgeGeneration += 1
        stored.removeAll()
    }
}
