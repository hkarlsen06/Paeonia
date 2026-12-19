import UIKit
// WidgetCenter is not marked Sendable, but reloading from the main actor is safe.
@preconcurrency import WidgetKit

/// Every reload the app asks WidgetKit for during sync. A request that arrives while the same
/// widget still reloads waits, and WidgetKit can hold it for half an hour, ignoring every request
/// after it. A partner's join wakes the app to publish several changes within a second, and that
/// left the drawing widget on the old drawing for half an hour. So a widget's first request goes
/// out at once, and the ones within `spacing` after it go out together when it has passed. A
/// reload took 0.1 to 0.2 seconds on a phone, so `spacing` leaves room for a slow one. WidgetKit
/// queues each widget kind on its own, and so does this. A background task keeps a backgrounded
/// app awake for the wait.
@MainActor
enum WidgetTimelineReloads {
    private static let spacing: Duration = .seconds(2)

    private static var lastSent: [String: ContinuousClock.Instant] = [:]
    private static var waiting: Set<String> = []
    private static var flush: Task<Void, Never>?
    private static var awake = UIBackgroundTaskIdentifier.invalid

    static func reload(_ kinds: some Sequence<String>) {
        let now = ContinuousClock.now
        for kind in Set(kinds) where !waiting.contains(kind) {
            if let sent = lastSent[kind], sent.duration(to: now) < spacing {
                waiting.insert(kind)
            } else {
                send(kind, at: now)
            }
        }
        guard !waiting.isEmpty, flush == nil else { return }
        awake = UIApplication.shared.beginBackgroundTask(withName: "Widget reload") { sendWaiting() }
        // Without that time a suspended app would keep the reload until it next opens.
        guard awake != .invalid else {
            sendWaiting()
            return
        }
        flush = Task {
            // A kind that starts waiting later can push the time back, so look again after each
            // wait. `sendWaiting` cancels this task when it goes out sooner.
            while let due = waiting.compactMap({ lastSent[$0] }).max()?.advanced(by: spacing), due > .now {
                do { try await Task.sleep(until: due) } catch { return }
            }
            guard !Task.isCancelled else { return }
            sendWaiting()
        }
    }

    private static func send(_ kind: String, at now: ContinuousClock.Instant) {
        lastSent[kind] = now
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }

    private static func sendWaiting() {
        flush?.cancel()
        flush = nil
        let now = ContinuousClock.now
        for kind in waiting.sorted() {
            send(kind, at: now)
        }
        waiting = []
        if awake != .invalid {
            UIApplication.shared.endBackgroundTask(awake)
            awake = .invalid
        }
    }
}
