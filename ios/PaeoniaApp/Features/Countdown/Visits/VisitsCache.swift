import Foundation
import Synchronization

/// The couple's visits and list as the server last sent them, for one signed-in person, so
/// the Us tab card and the visit screen show them offline and right after launch. It also
/// keeps this person's refused writes until they dismiss the message about them, the day the
/// "When do you meet next?" card comes back after they moved it down, and the visit whose
/// countdown they moved down.
protocol VisitsCaching: Actor {
    func state(ownerUserID: UUID) -> VisitsLocalState
    func store(_ state: VisitsLocalState, ownerUserID: UUID)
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
    private static let mutationVersion = Mutex<UInt64>(0)

    private let directoryURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var cachedStates: [UUID: VisitsLocalState] = [:]
    private var cacheVersion: UInt64 = FileVisitsCache.mutationVersion.withLock { $0 }

    init(directoryURL: URL = FileVisitsCache.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
    }

    private func syncCacheVersion() {
        let current = Self.mutationVersion.withLock { $0 }
        if cacheVersion != current {
            cachedStates.removeAll()
            cacheVersion = current
        }
    }

    private func finishMutation(keepOwnCache: () -> Void) {
        let expected = cacheVersion &+ 1
        let next = Self.mutationVersion.withLock { version -> UInt64 in
            version &+= 1
            return version
        }
        if next == expected {
            keepOwnCache()
        } else {
            cachedStates.removeAll()
        }
        cacheVersion = next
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

    init(_ visits: CoupleVisits = CoupleVisits(), refusals: [VisitsRefusal] = [], ownerUserID: UUID? = nil) {
        stored = ownerUserID.map { [$0: VisitsLocalState(visits: visits, refusals: refusals)] } ?? [:]
    }

    func state(ownerUserID: UUID) -> VisitsLocalState {
        stored[ownerUserID] ?? VisitsLocalState()
    }

    func store(_ state: VisitsLocalState, ownerUserID: UUID) {
        stored[ownerUserID] = state
    }

    func clearAll() {
        stored.removeAll()
    }
}
