import Foundation
import MapLibre
import UIKit

/// The map tiles MapLibre kept on disk show the areas around both partners' places, so privacy
/// purges clear them. MapLibre pauses its tile database while the app is in the background and
/// resumes it in the foreground, and a clear asked for meanwhile finishes only then. A purge in a
/// background wake, such as the history refresh when the partner joins, would hold that wake until
/// the person next opened the app, and the partner's phone would wait for the confirmation all
/// that time. So a purge waits at most `deadline`. A saved marker repeats the clear at launch,
/// before any map view exists, and whenever the app becomes active, until one finishes. MapLibre
/// runs requests in order, so a clear that starts first goes ahead of every later map read.
@MainActor
final class MapTileCache {
    typealias Clearing = @MainActor (@escaping @MainActor @Sendable ((any Error)?) -> Void) -> Void

    static let shared = MapTileCache(observesApp: true)

    private static let pendingKey = "privacy.mapTileClearPending.v1"

    private let defaults: UserDefaults
    private let deadline: Duration
    private let clearCache: Clearing
    private let protectedDataAvailable: () -> Bool
    private var observers: [any NSObjectProtocol] = []

    init(
        defaults: UserDefaults = .standard,
        deadline: Duration = .seconds(1),
        protectedDataAvailable: @escaping () -> Bool = { UIApplication.shared.isProtectedDataAvailable },
        clearCache: @escaping Clearing = MapTileCache.clearMapLibre,
        observesApp: Bool = false
    ) {
        self.defaults = defaults
        self.deadline = deadline
        self.protectedDataAvailable = protectedDataAvailable
        self.clearCache = clearCache
        guard observesApp else { return }
        let names: [Notification.Name] = [
            UIApplication.didBecomeActiveNotification, UIApplication.protectedDataDidBecomeAvailableNotification,
        ]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MapTileCache.shared.finishPendingClear() }
            }
        }
    }

    var isPending: Bool { defaults.string(forKey: Self.pendingKey) != nil }

    /// Throws only when MapLibre reports a failure before `deadline`.
    func clear() async throws {
        guard let clearing = start() else { return }
        do {
            try await PaeoniaConvexClient.withDeadline(deadline) { try await clearing.value }
        } catch let error as URLError where error.code == .timedOut {
            // Still queued. MapLibre runs it when the app is next in the foreground.
        }
    }

    /// Repeats a clear that the app quit before, or that failed, until one finishes.
    func finishPendingClear() {
        guard isPending else { return }
        _ = start()
    }

    /// Nil when the device is still locked after a restart. MapLibre's database can't open
    /// then, so the marker waits for the unlock.
    private func start() -> Task<Void, any Error>? {
        let token = UUID().uuidString
        defaults.set(token, forKey: Self.pendingKey)
        guard protectedDataAvailable() else { return nil }
        let (done, finish) = AsyncThrowingStream<Void, any Error>.makeStream()
        clearCache { [weak self] error in
            if let error {
                finish.finish(throwing: error)
                return
            }
            self?.finished(token)
            finish.finish()
        }
        return Task { for try await _ in done {} }
    }

    private func finished(_ token: String) {
        // A later clear owns the marker until its own clear finishes.
        guard defaults.string(forKey: Self.pendingKey) == token else { return }
        defaults.removeObject(forKey: Self.pendingKey)
    }

    private static func clearMapLibre(_ done: @escaping @MainActor @Sendable ((any Error)?) -> Void) {
        MLNOfflineStorage.shared.clearAmbientCache { error in
            // MapLibre calls back on the main queue.
            MainActor.assumeIsolated { done(error) }
        }
    }
}
