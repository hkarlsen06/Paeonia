import Foundation
import Observation

/// Show the saved copy only while the same account and relationship are open.
@Observable
@MainActor
final class EncryptionUnconfirmedReview {
    struct Snapshot {
        let identity: EncryptionIdentity
        var items: [UnconfirmedDelivery]
    }

    private let service: UnconfirmedDeliveries
    private let current: @MainActor () -> EncryptionIdentity?
    private var loaded: Snapshot?
    @ObservationIgnored private var read: UUID?
    private(set) var removing: UUID?
    private(set) var failures = 0

    init(service: UnconfirmedDeliveries, current: @escaping @MainActor () -> EncryptionIdentity?) {
        self.service = service
        self.current = current
    }

    var identity: EncryptionIdentity? { current() }

    var snapshot: Snapshot? {
        guard let loaded, loaded.identity == identity, !loaded.items.isEmpty else { return nil }
        return loaded
    }

    func observe(changes: AsyncStream<LocalStoreChange> = LocalStoreChanges.changes(in: .pendingOperations)) async {
        guard !Task.isCancelled else { return }
        let owner = identity
        if loaded?.identity != owner {
            loaded = nil
            removing = nil
        }
        guard let owner else { return }
        await reload(owner)
        for await change in changes {
            guard !Task.isCancelled, identity == owner else { return }
            if change.ownerUserID == nil || change.ownerUserID == owner.userID {
                await reload(owner)
            }
        }
    }

    private func reload(_ owner: EncryptionIdentity) async {
        let attempt = UUID()
        read = attempt
        defer {
            if read == attempt { read = nil }
        }
        do {
            let items = try await service.list(owner)
            guard !Task.isCancelled, identity == owner, read == attempt else { return }
            loaded = Snapshot(identity: owner, items: items)
        } catch {
            guard !Task.isCancelled, identity == owner, read == attempt else { return }
            failures += 1
        }
    }

    func remove(_ item: UnconfirmedDelivery, for owner: EncryptionIdentity) async {
        guard !Task.isCancelled, removing == nil, let snapshot, snapshot.identity == owner,
              snapshot.items.contains(item) else { return }
        removing = item.id
        defer {
            if loaded?.identity == owner { removing = nil }
        }
        do {
            try await service.remove(owner, item)
            guard identity == owner, loaded?.identity == owner else { return }
            loaded?.items.removeAll { $0 == item }
            // A read already in flight may contain both this row and a new one.
            // Replace it with a read of the committed list.
            if read != nil { await reload(owner) }
        } catch {
            guard !Task.isCancelled, identity == owner else { return }
            failures += 1
        }
    }
}
