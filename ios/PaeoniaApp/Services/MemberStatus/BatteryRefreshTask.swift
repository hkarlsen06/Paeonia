import BackgroundTasks
import Foundation
import Synchronization

/// Asks iOS to wake Paeonia about an hour after the last battery report the server kept, so the
/// partner sees a recent level while the app stays closed. iOS picks the time from how often the
/// person uses the app, and runs nothing after a force quit, in Low Power Mode or with Background
/// App Refresh off. A run reports the battery and asks for the next one. A phone that is signed out,
/// or whose battery the server does not keep, stops asking (`MemberStatusReporter`).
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

    /// Replaces the request that waits, so the next run comes an hour from now. Off the main thread,
    /// as Apple asks. A failure, such as Background App Refresh turned off, leaves the battery to the
    /// other wakes.
    @concurrent
    static func schedule() async {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        try? await BGTaskScheduler.shared.submitTaskRequest(request)
    }

    static func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }

    private static func run(_ task: BGTask) {
        let completion = Completion(task)
        let work = Task { @MainActor in
            // Asked again first, so a run that cannot report, such as one that iOS ends early, finds
            // Clerk still loading or the phone offline, does not end the chain.
            await schedule()
            let accountID = await PaeoniaClerk.loadedAccountID()
            if accountID == nil, PaeoniaClerk.hasLoaded, ClerkKeychainState.current() != .locked {
                // Nobody is signed in, so nothing is reported until someone signs in.
                cancel()
            } else if accountID != nil, !Task.isCancelled {
                await MemberStatusReporter.shared.reportBattery()
            }
            completion.finish(success: !Task.isCancelled)
        }
        task.expirationHandler = {
            work.cancel()
            completion.finish(success: false)
        }
    }

    /// Marks the task completed once, whether the work or iOS's deadline comes first. iOS lets any
    /// thread complete a task, and `done` lets only the first call through.
    private final class Completion: @unchecked Sendable {
        private let task: BGTask
        private let done = Mutex(false)

        init(_ task: BGTask) {
            self.task = task
        }

        func finish(success: Bool) {
            let isFirst = done.withLock { done in
                defer { done = true }
                return !done
            }
            if isFirst {
                task.setTaskCompleted(success: success)
            }
        }
    }
}
