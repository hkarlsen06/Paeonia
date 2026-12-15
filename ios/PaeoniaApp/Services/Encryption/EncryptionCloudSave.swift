import Foundation

/// An alert can already be on screen when a live directory read starts.
/// Reserve one turn for this explicit choice. A lock or sign-out cancels
/// both the waiting turn and a read that precedes the Keychain write.
@MainActor
final class EncryptionCloudSave {
    private var next: CheckedContinuation<Bool, Never>?
    private var read: Task<EncryptionResolution, Error>?

    func wait(behind activity: EncryptionActivity?) async -> Bool {
        guard next == nil, activity == .observing || activity == .refreshing else { return false }
        return await withCheckedContinuation { next = $0 }
    }

    func resume() -> Bool {
        guard let next else { return false }
        self.next = nil
        next.resume(returning: true)
        return true
    }

    func cancel() {
        next?.resume(returning: false)
        next = nil
        read?.cancel()
    }

    func save(on device: UUID, using coordinator: EncryptionCoordinator) async throws -> EncryptionResolution {
        try Task.checkCancellation()
        let task = Task { try await coordinator.resolve(.enableCloudRecovery(device: device)) }
        read = task
        defer { read = nil }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    static func failure(_ error: any Error) -> EncryptionAccessIssue {
        if error is EncryptionCoordinator.CloudWriteFailure { return .cloudUnavailable }
        if error is URLError || PaeoniaFailure(error) == .offline { return .offline }
        if case ContentProtectionError.revoked = error { return .revoked }
        return .unavailable
    }
}
