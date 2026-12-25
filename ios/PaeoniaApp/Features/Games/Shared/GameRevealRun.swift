import Foundation

/// One beat of a reveal: what happens, in seconds after the reveal starts.
nonisolated struct GameRevealStep<Event: Equatable & Sendable>: Equatable, Sendable {
    let at: TimeInterval
    let event: Event
}

/// Plays the beats of a reveal for the timeline that owns it.
///
/// Every run has an id and each step checks it after sleeping, so no step or
/// haptic can happen after `cancel`.
final class GameRevealRun {
    /// The current run. `start` and `cancel` change it.
    private(set) var id = 0
    private var task: Task<Void, Never>?

    /// Sends each step's event to `apply` at its time, then calls `finish`.
    func start<Event>(
        _ steps: [GameRevealStep<Event>],
        apply: @escaping (Event) -> Void,
        finish: @escaping () -> Void
    ) {
        id += 1
        let id = id
        task = Task { [weak self] in
            var elapsed: TimeInterval = 0
            for step in steps {
                let wait = step.at - elapsed
                if wait > 0 {
                    try? await Task.sleep(for: .seconds(wait))
                    elapsed = step.at
                }
                guard id == self?.id, !Task.isCancelled else { return }
                apply(step.event)
            }
            guard id == self?.id, !Task.isCancelled else { return }
            finish()
        }
    }

    func cancel() {
        id += 1
        task?.cancel()
        task = nil
    }
}
