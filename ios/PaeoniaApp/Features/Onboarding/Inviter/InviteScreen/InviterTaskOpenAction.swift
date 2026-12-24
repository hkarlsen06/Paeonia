import SwiftUI

/// What the person has open on the invite screen while they wait. The root keeps that screen up
/// meanwhile, so a partner who joins doesn't pull the person out of it.
enum InviterTask {
    /// The first questions. The root says in a banner that the partner joined.
    case question
    /// The letter's paper, which says it itself (`WaitingLetterNews`).
    case letter
}

extension EnvironmentValues {
    /// Told which task of the invite screen opened, and nil when it closes.
    @Entry var inviterTaskOpenChanged = InviterTaskOpenAction { _ in }
    /// The name of the partner who joined while a task was open.
    @Entry var inviterTaskJoiner: String?
}

/// Wraps the closure so the environment can compare it. The root sets it once, so every
/// copy counts as equal and a new closure on each root update doesn't redraw the screen.
struct InviterTaskOpenAction: Equatable {
    let action: (InviterTask?) -> Void

    func callAsFunction(_ task: InviterTask?) {
        action(task)
    }

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}
