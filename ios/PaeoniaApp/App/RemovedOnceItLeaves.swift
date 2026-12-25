import SwiftUI

/// Takes a screen down for good once its fade-out has had its time. SwiftUI keeps a screen that leaves until
/// every animation in it has ended, and one that repeats, such as a loading pulse, never does. The signed-in app
/// then lived on unseen after signing out, with its live feeds and the partner's avatar over the welcome screen.
struct RemovedOnceItLeaves<Content: View>: View {
    let departure: ScreenDeparture
    /// Reads observable state. The screen can come back before `departure` has heard of it.
    let isCurrent: @MainActor () -> Bool
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            if isCurrent() || !departure.isOver { content }
        }
    }
}

/// Times how long a screen may still show once another has taken its place. The view that swaps the screens owns
/// this and runs `follow`: a screen that leaves still redraws when what it observes changes, but gets no new values
/// and starts no new tasks.
@MainActor
@Observable
final class ScreenDeparture {
    private(set) var isOver = false

    func follow(isCurrent: Bool) async {
        if !isCurrent {
            do { try await Task.sleep(for: PaeoniaMotion.stateChangeSettled) } catch { return }
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { isOver = !isCurrent }
    }
}
