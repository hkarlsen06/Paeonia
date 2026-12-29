import Foundation
import Synchronization
import UIKit

/// Sends files that start while the app is awake without being on the screen.
///
/// iOS puts off a background transfer that starts then, whatever `isDiscretionary` says. A photo of 47 kB still lay
/// there after a minute on Wi-Fi (seen on an iPhone on 2026-12-29). So the app sends the file itself for as long as
/// iOS keeps it awake, and only what isn't there by then goes on as a background transfer.
nonisolated final class HurriedUploads: Sendable {
    private struct State {
        /// Until iOS says otherwise, because it also starts the app without a screen.
        var isOffScreen = true
        var running: [UploadTicket: Task<Void, Never>] = [:]
    }

    /// Enough to start the background transfer before iOS pauses the app.
    private static let reserve: TimeInterval = 8
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    private let state = Mutex(State())

    /// Lives as long as the app, and so do its observers.
    init() {
        let moments: [(Notification.Name, Bool)] = [
            (UIApplication.didEnterBackgroundNotification, true),
            (UIApplication.willEnterForegroundNotification, false),
            (UIApplication.didBecomeActiveNotification, false),
        ]
        for (name, isOffScreen) in moments {
            // swiftlint:disable:next discarded_notification_center_observer
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.state.withLock { $0.isOffScreen = isOffScreen }
            }
        }
    }

    var isEmpty: Bool { state.withLock(\.running.isEmpty) }
    var isOnScreen: Bool { !state.withLock(\.isOffScreen) }

    func tickets(of operations: Set<UUID>) -> Set<UploadTicket> {
        state.withLock { state in Set(state.running.keys.filter { operations.contains($0.operation) }) }
    }

    /// Returns false when the app is on the screen, where iOS starts a background transfer at once. Otherwise calls
    /// one of the two, unless the file is cancelled: `ended` with the server's answer, or `handOver` when time or the
    /// connection ran out first. Both get the bytes that were sent.
    func take(
        _ file: URL, _ request: URLRequest, ticket: UploadTicket,
        ended: @escaping @Sendable (UploadOutcome, Int64) -> Void, handOver: @escaping @Sendable (Int64) -> Void
    ) -> Bool {
        state.withLock { state in
            guard state.isOffScreen else { return false }
            state.running[ticket] = Task {
                let token = await BackgroundTaskToken(name: "Send a file while closed")
                let counter = SentBytes()
                let outcome = await Self.send(file, request, counter)
                // The lock is held for the change of hands, so a cancel finds the file on one side or the other.
                let isOurs = self.state.withLock { state in
                    guard state.running[ticket] != nil else { return false }
                    if outcome == nil {
                        handOver(counter.count)
                        state.running[ticket] = nil
                    }
                    return true
                }
                if isOurs, let outcome {
                    ended(outcome, counter.count)
                    self.state.withLock { $0.running[ticket] = nil }
                }
                // The queue asks for time of its own when it starts its next run.
                try? await Task.sleep(for: .seconds(2))
                await token.end()
            }
            return true
        }
    }

    func cancel(_ operations: Set<UUID>) {
        state.withLock { state in
            for ticket in state.running.keys where operations.contains(ticket.operation) {
                state.running.removeValue(forKey: ticket)?.cancel()
            }
        }
    }

    /// Nil when no answer came in time.
    private static func send(_ file: URL, _ request: URLRequest, _ counter: SentBytes) async -> UploadOutcome? {
        let answer = try? await withThrowingTaskGroup(of: (Data, URLResponse)?.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await session.upload(for: request, fromFile: file, delegate: counter) }
            group.addTask {
                // Without end while the app is on the screen.
                while await UIApplication.shared.backgroundTimeRemaining > reserve {
                    try await Task.sleep(for: .milliseconds(500))
                }
                return nil
            }
            return try await group.next().flatMap(\.self)
        }
        return answer.flatMap { reply, response in UploadOutcome(response, reply: reply) }
    }
}

private nonisolated final class SentBytes: NSObject, URLSessionTaskDelegate {
    private let total = Atomic<Int64>(0)
    var count: Int64 { total.load(ordering: .relaxed) }

    func urlSession(
        _: URLSession, task _: URLSessionTask, didSendBodyData bytes: Int64, totalBytesSent _: Int64,
        totalBytesExpectedToSend _: Int64
    ) {
        total.add(bytes, ordering: .relaxed)
    }
}
