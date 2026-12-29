import Foundation
import Synchronization
import UIKit
import UniformTypeIdentifiers

extension NSItemProvider {
    /// Runs `read` on the file where it lies. When iOS has to make a copy, it deletes it as soon as `read` is done.
    /// Stops when the task is cancelled.
    nonisolated func withFile<Value: Sendable>(
        _ type: UTType, _ read: @escaping @Sendable (URL) async throws -> Value
    ) async throws -> Value {
        let reading = FileReading()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let loading = loadInPlaceFileRepresentation(forTypeIdentifier: type.identifier) { url, _, error in
                    continuation.resume(with: Result {
                        guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                        let isScoped = url.startAccessingSecurityScopedResource()
                        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
                        var result: Result<Value, any Error>?
                        var failure: NSError?
                        NSFileCoordinator().coordinate(readingItemAt: url, error: &failure) { file in
                            result = Result { try reading.run { try await read(file) } }
                        }
                        guard let result else { throw failure ?? CocoaError(.fileReadUnknown) }
                        return try result.get()
                    })
                }
                reading.canStop { loading.cancel() }
            }
        } onCancel: {
            reading.stop()
        }
    }

    /// Only a web page. A link to a file on this phone would mean nothing to the partner.
    nonisolated func link() async -> URL? {
        let url = await withCheckedContinuation { continuation in
            _ = loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
        return url.flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0 : nil }
    }

    nonisolated func text() async -> String? {
        let text = await withCheckedContinuation { continuation in
            _ = loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
        }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// iOS takes a file away when its callback returns, so the callback's own thread waits for the reading. That is
/// never the main one.
nonisolated private final class FileReading: Sendable {
    private struct State {
        var isStopped = false
        var steps: [@Sendable () -> Void] = []
    }

    private let state = Mutex(State())

    func run<Value: Sendable>(_ read: @escaping @Sendable () async throws -> Value) throws -> Value {
        dispatchPrecondition(condition: .notOnQueue(.main))
        let result = Mutex<Result<Value, any Error>?>(nil)
        let done = DispatchSemaphore(value: 0)
        let task = Task.detached {
            let value: Result<Value, any Error>
            do { value = .success(try await read()) } catch { value = .failure(error) }
            result.withLock { $0 = value }
            done.signal()
        }
        canStop { task.cancel() }
        done.wait()
        guard let value = result.withLock({ $0 }) else { throw CancellationError() }
        return try value.get()
    }

    /// At once when it is stopped already.
    func canStop(_ step: @escaping @Sendable () -> Void) {
        let isStopped = state.withLock {
            if !$0.isStopped { $0.steps.append(step) }
            return $0.isStopped
        }
        if isStopped { step() }
    }

    func stop() {
        let steps = state.withLock {
            $0.isStopped = true
            defer { $0.steps = [] }
            return $0.steps
        }
        for step in steps { step() }
    }
}
