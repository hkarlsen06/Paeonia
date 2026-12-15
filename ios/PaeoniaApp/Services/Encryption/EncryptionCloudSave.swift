import Foundation
import Observation

/// An alert can already be on screen when a live directory read starts.
/// Reserve one turn for this explicit choice. A lock or sign-out cancels
/// both the waiting turn and a read that precedes the Keychain write.
@MainActor
@Observable
final class EncryptionCloudSave {
    @ObservationIgnored private var next: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var read: Task<EncryptionResolution, Error>?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?
    var pending: Bool { deadline != nil }

    func begin(behind activity: EncryptionActivity?, lifetime: Duration) async -> Bool {
        guard !pending, !Task.isCancelled,
              activity == nil || activity == .observing || activity == .refreshing else { return false }
        let until = ContinuousClock.now.advanced(by: lifetime)
        deadline = until
        timeout = Task { [weak self] in
            try? await Task.sleep(until: until, clock: .continuous)
            if !Task.isCancelled { self?.cancel() }
        }
        guard activity != nil else { return true }
        return await withCheckedContinuation { next = $0 }
    }

    func resume() -> Bool {
        guard let next else { return false }
        self.next = nil
        next.resume(returning: true)
        return true
    }

    func finish(_ action: EncryptionAction) {
        if action.isCloudSave { cancel() }
    }

    func cancel() {
        timeout?.cancel()
        timeout = nil
        deadline = nil
        next?.resume(returning: false)
        next = nil
        read?.cancel()
    }

    func save(on device: UUID, using coordinator: EncryptionCoordinator) async throws -> EncryptionResolution {
        try Task.checkCancellation()
        guard let deadline, ContinuousClock.now < deadline else { throw ContentProtectionError.staleRevision }
        let task = Task {
            try await coordinator.resolve(.enableCloudRecovery(device: device), cloudDeadline: deadline)
        }
        read = task
        defer { read = nil }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    static func failure(_ error: any Error) -> EncryptionAccessIssue {
        if let failure = error as? EncryptionCoordinator.CloudWriteFailure {
            return failure.mayHaveSaved ? .cloudUnconfirmed : .cloudUnavailable
        }
        if error is URLError || PaeoniaFailure(error) == .offline { return .offline }
        if case ContentProtectionError.revoked = error { return .revoked }
        return .unavailable
    }
}
