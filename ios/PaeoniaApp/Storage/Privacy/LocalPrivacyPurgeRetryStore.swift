import Foundation

nonisolated enum LocalPrivacyPurgeResult: Equatable, Sendable {
    case completed
    case recordsPendingRetry
    case recordsFailedWithoutDurableRetry

    var isComplete: Bool {
        self == .completed
    }
}

nonisolated enum LocalPrivacyPurgeRetryResult: Equatable, Sendable {
    case completed
    case recordsPendingRetry
}

nonisolated enum LocalPrivateFileGroup: String, Codable, CaseIterable, Sendable {
    case approval, invitations, exports, sealedOperations, mediaUploads, recoveryFiles, caches, stories, shareMenu
}

nonisolated struct LocalPrivacyPurgeRequest: Codable, Equatable, Sendable {
    enum Step: Codable, Hashable, CaseIterable, Sendable {
        case files(LocalPrivateFileGroup)
        case records
        case spotlight

        static let allCases = LocalPrivateFileGroup.allCases.map(Step.files) + [.records, .spotlight]
    }

    let ownerUserID: UUID
    let scope: LocalPrivacyPurgeScope
    // Older ledgers have only the owner and scope. Treat them as interrupted
    // before the first deletion. A new request always has its own revision.
    private var revision: UUID? = UUID()
    private var unfinished: [Step: LocalPrivacyPurgeScope]?

    init(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) {
        self.ownerUserID = ownerUserID
        self.scope = scope
    }

    var pending: [Step: LocalPrivacyPurgeScope] {
        if let unfinished { return unfinished }
        var result: [Step: LocalPrivacyPurgeScope] = [.records: scope, .spotlight: scope]
        let groups: [LocalPrivateFileGroup] = scope == .relationshipAccessHidden
            ? [.approval, .exports, .caches, .stories, .shareMenu] : LocalPrivateFileGroup.allCases
        for group in groups { result[.files(group)] = scope }
        return result
    }

    func remaining(_ steps: [Step: LocalPrivacyPurgeScope]) -> Self? {
        guard !steps.isEmpty else { return nil }
        var request = self
        request.unfinished = steps
        return request
    }

    /// This request once Spotlight is empty, or nil when nothing else is left.
    var finishingSpotlight: Self? {
        var steps = pending
        steps[.spotlight] = nil
        return remaining(steps)
    }

    /// Whether `other` is this request, maybe with fewer steps left. A merge makes a new one.
    func isSameRequest(as other: Self) -> Bool {
        ownerUserID == other.ownerUserID && revision == other.revision
    }

    nonisolated func merging(_ other: LocalPrivacyPurgeRequest) -> LocalPrivacyPurgeRequest {
        precondition(ownerUserID == other.ownerUserID)
        var request = Self(ownerUserID: ownerUserID, scope: scope.merging(other.scope))
        // A stale Spotlight retry must not turn a later temporary hide into
        // another sign-out. Merge only the work that still overlaps.
        request.unfinished = pending.merging(other.pending) { $0.merging($1) }
        return request
    }
}

nonisolated protocol LocalPrivacyPurgeRetryStoring: Actor {
    @discardableResult func enqueue(_ request: LocalPrivacyPurgeRequest) throws -> LocalPrivacyPurgeRequest
    func pendingRequests() throws -> [LocalPrivacyPurgeRequest]
    func request(for ownerUserID: UUID) throws -> LocalPrivacyPurgeRequest?
    func replace(_ request: LocalPrivacyPurgeRequest, with remaining: LocalPrivacyPurgeRequest?) throws
}

actor UserDefaultsLocalPrivacyPurgeRetryStore {
    /// Every purge service shares this one, so each read-change-write of the
    /// ledger runs alone. Two instances on the same key could drop a request.
    static let shared = UserDefaultsLocalPrivacyPurgeRetryStore()

    private static let storageKey = "privacy.pendingRecordPurges.v1"

    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    @discardableResult
    func enqueue(_ request: LocalPrivacyPurgeRequest) throws -> LocalPrivacyPurgeRequest {
        var requests = try load()
        let queued = requests[request.ownerUserID]?.merging(request) ?? request
        requests[request.ownerUserID] = queued
        try save(requests)
        return queued
    }

    func pendingRequests() throws -> [LocalPrivacyPurgeRequest] {
        try load().values.sorted {
            $0.ownerUserID.uuidString < $1.ownerUserID.uuidString
        }
    }

    func request(for ownerUserID: UUID) throws -> LocalPrivacyPurgeRequest? {
        try load()[ownerUserID]
    }

    func replace(_ request: LocalPrivacyPurgeRequest, with remaining: LocalPrivacyPurgeRequest?) throws {
        var requests = try load()
        guard requests[request.ownerUserID] == request else { return }
        requests[request.ownerUserID] = remaining
        try save(requests)
    }

    private func load() throws -> [UUID: LocalPrivacyPurgeRequest] {
        guard let data = defaults.data(forKey: Self.storageKey) else {
            return [:]
        }
        let requests = try decoder.decode([LocalPrivacyPurgeRequest].self, from: data)
        return Dictionary(uniqueKeysWithValues: requests.map { ($0.ownerUserID, $0) })
    }

    private func save(_ requests: [UUID: LocalPrivacyPurgeRequest]) throws {
        if requests.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
            return
        }
        let orderedRequests = requests.values.sorted {
            $0.ownerUserID.uuidString < $1.ownerUserID.uuidString
        }
        defaults.set(try encoder.encode(orderedRequests), forKey: Self.storageKey)
    }
}

extension UserDefaultsLocalPrivacyPurgeRetryStore: LocalPrivacyPurgeRetryStoring {}

private extension LocalPrivacyPurgeScope {
    nonisolated func merging(_ other: LocalPrivacyPurgeScope) -> LocalPrivacyPurgeScope {
        switch (self, other) {
        case (.departingUser, _), (_, .departingUser):
            return .departingUser
        case let (
            .relationshipContentPurged(clearAccessSnapshot: lhs),
            .relationshipContentPurged(clearAccessSnapshot: rhs)
        ):
            return .relationshipContentPurged(clearAccessSnapshot: lhs || rhs)
        case let (.relationshipContentPurged(clearAccessSnapshot), _),
             let (_, .relationshipContentPurged(clearAccessSnapshot)):
            return .relationshipContentPurged(clearAccessSnapshot: clearAccessSnapshot)
        case (.relationshipAccessHidden, .relationshipAccessHidden):
            return .relationshipAccessHidden
        }
    }
}
