import SwiftUI

/// Fires the full-screen petal shower and its haptic. Read it with `@Environment(\.petalShower)`.
/// It does nothing outside `PaeoniaPetalShowerHost`.
struct PetalShowerAction {
    fileprivate var fire: (_ seed: String, _ hearts: Bool, _ delay: TimeInterval) -> Void = { _, _, _ in }
    fileprivate var stop: (String) -> Void = { _ in }

    /// The same seed gives the same shower. `delay` lets a screen finish appearing first.
    func callAsFunction(seed: String, hearts: Bool = false, after delay: TimeInterval = 0) {
        fire(seed, hearts, delay)
    }

    /// The departing screen can cancel its own shower, even while it is waiting to start.
    func cancel(seed: String) {
        stop(seed)
    }
}

extension EnvironmentValues {
    @Entry var petalShower = PetalShowerAction()
}

/// Draws the petal shower over the whole window, so a card inside a scroll view can fire one too.
/// Sits once at the app's root. Under Reduce Motion the petals don't draw and only the haptic
/// plays.
struct PaeoniaPetalShowerHost: ViewModifier {
    private struct Run {
        let start: Date
        let seed: String
        let hearts: Bool
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeSeed: String?
    @State private var run: Run?
    @State private var task: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .environment(\.petalShower, PetalShowerAction(fire: fire, stop: { seed in
                if activeSeed == seed { stop() }
            }))
            .overlay {
                if activeSeed != nil {
                    PaeoniaWindowTouches(changed: { down in
                        if down { stop() }
                    })
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                if let run {
                    PaeoniaPetalShower(start: run.start, seed: run.seed, hearts: run.hearts)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { stop() }
            }
            .onChange(of: reduceMotion) { stop() }
            .onDisappear { stop() }
    }

    private func stop() {
        task?.cancel()
        task = nil
        run = nil
        activeSeed = nil
    }

    private func fire(seed: String, hearts: Bool, delay: TimeInterval) {
        stop()
        guard scenePhase == .active else { return }
        activeSeed = seed
        task = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            let start = Date.now
            if !reduceMotion {
                run = Run(start: start, seed: seed, hearts: hearts)
            }
            await PaeoniaHaptics.petalShowerFired(reduceMotion: reduceMotion)
            if !reduceMotion {
                let remaining = PaeoniaPetalShower.duration + start.timeIntervalSinceNow
                try? await Task.sleep(for: .seconds(max(0, remaining)))
            }
            guard !Task.isCancelled else { return }
            run = nil
            task = nil
            activeSeed = nil
        }
    }
}
