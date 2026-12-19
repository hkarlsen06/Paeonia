import UIKit
// WidgetCenter is not marked Sendable, but reloading from the main actor is safe.
@preconcurrency import WidgetKit

/// Every reload the app asks WidgetKit for during sync. A request that arrives while the same
/// widget still reloads waits, and WidgetKit can hold it for half an hour, ignoring every request
/// after it. A partner's join wakes the app to publish several changes within a second, and that
/// left the drawing widget on the old drawing for half an hour. So the first request goes out at
/// once, and the ones within `spacing` after it go out together when it has passed. A reload took
/// 0.1 to 0.2 seconds on a phone, so `spacing` leaves room for a slow one. A background task keeps
/// a backgrounded app awake for that wait.
@MainActor
enum WidgetTimelineReloads {
    private static let spacing: Duration = .seconds(2)

    private static var waiting: Set<String> = []
    private static var lastSent: ContinuousClock.Instant?
    private static var flush: Task<Void, Never>?
    private static var awake = UIBackgroundTaskIdentifier.invalid

    static func reload(_ kinds: some Sequence<String>) {
        waiting.formUnion(kinds)
        guard flush == nil, !waiting.isEmpty else { return }
        guard let lastSent, lastSent.duration(to: .now) < spacing else {
            send()
            return
        }
        awake = UIApplication.shared.beginBackgroundTask(withName: "Widget reload") { send() }
        // Without that time a suspended app would keep the reload until it next opens.
        guard awake != .invalid else {
            send()
            return
        }
        flush = Task {
            // `send` cancels this task when it goes out sooner, and a later wait owns `flush` then.
            do { try await Task.sleep(until: lastSent.advanced(by: spacing)) } catch { return }
            guard !Task.isCancelled else { return }
            send()
        }
    }

    private static func send() {
        flush?.cancel()
        flush = nil
        if !waiting.isEmpty {
            lastSent = .now
            for kind in waiting.sorted() {
                WidgetCenter.shared.reloadTimelines(ofKind: kind)
            }
            waiting = []
        }
        if awake != .invalid {
            UIApplication.shared.endBackgroundTask(awake)
            awake = .invalid
        }
    }
}
