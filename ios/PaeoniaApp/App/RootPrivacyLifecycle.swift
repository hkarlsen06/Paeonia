import Foundation

final class RootPrivacyLifecycle {
    private let syncService: any PaeoniaSyncing
    private let retryDelay: Duration
    private var recoveryTask: Task<Void, Never>?
    private(set) var hasPendingRetry = false

    init(syncService: any PaeoniaSyncing, retryDelay: Duration = .seconds(30)) {
        self.syncService = syncService
        self.retryDelay = retryDelay
    }

    @discardableResult
    func retryPending() async -> Bool {
        let result = await syncService.retryPendingPrivacyPurges()
        hasPendingRetry = result == .recordsPendingRetry
        return result == .completed
    }

    /// Returns true only when this call completed work that was pending before
    /// the foreground transition, so Root knows to resolve access again.
    func retryPendingOnForeground() async -> Bool {
        guard hasPendingRetry else {
            return false
        }

        return await retryPending()
    }

    func record(_ result: LocalPrivacyPurgeResult) {
        hasPendingRetry = !result.isComplete
    }

    func cancelRecovery() {
        recoveryTask?.cancel()
        recoveryTask = nil
    }

    func scheduleRecovery(
        onCompleted: @escaping @MainActor @Sendable () async -> Void
    ) {
        guard recoveryTask == nil else {
            return
        }

        recoveryTask = Task { [weak self] in
            defer { self?.recoveryTask = nil }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: self?.retryDelay ?? .zero)
                } catch {
                    return
                }

                guard let self else {
                    return
                }
                guard await self.retryPending() else {
                    continue
                }

                await onCompleted()
                // `onCompleted` can leave another purge pending, and `scheduleRecovery` does
                // nothing while this task runs, so this loop retries that one too.
                guard self.hasPendingRetry else {
                    return
                }
            }
        }
    }
}
