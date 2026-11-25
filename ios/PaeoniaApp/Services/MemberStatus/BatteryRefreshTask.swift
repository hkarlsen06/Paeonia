import BackgroundTasks
import Foundation

/// Asks iOS to wake Paeonia about an hour after the last battery report, so the partner sees a
/// recent level while the app stays closed. iOS picks the time from how often the person uses the
/// app, and runs nothing after a force quit, in Low Power Mode or with Background App Refresh off.
/// A run reports the battery and asks for the next one. A signed-out phone stops asking.
nonisolated enum BatteryRefreshTask {
    /// Listed under `BGTaskSchedulerPermittedIdentifiers` in Info.plist.
    static let identifier = "no.paeonia.app.battery-refresh"
    static let interval: TimeInterval = 60 * 60

    /// Call before the app finishes launching.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            run(task)
        }
    }

    /// Replaces the request that waits, so the next run comes an hour after the last report.
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        // A failure, such as Background App Refresh turned off, leaves the battery to the other wakes.
        BGTaskScheduler.shared.submitTaskRequest(request) { _ in }
    }

    private static func run(_ task: BGTask) {
        // `BGTask` is not `Sendable`, and iOS lets any thread mark it completed.
        nonisolated(unsafe) let task = task
        let work = Task { @MainActor in
            guard await PaeoniaClerk.loadedAccountID() != nil else {
                task.setTaskCompleted(success: true)
                return
            }
            // Asked again first, so a report that fails offline does not end the chain.
            schedule()
            await MemberStatusReporter.shared.reportBattery()
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = { work.cancel() }
    }
}
