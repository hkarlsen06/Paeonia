import Foundation
import SwiftUI

/// What the arrival asks of the paywall under it.
nonisolated enum PaywallArrivalCue: Equatable, Sendable {
    case none
    /// The offer waits unseen but laid out, so the header can publish where the mark lands.
    case holding
    /// The paywall enters. The header's own mark or drawing stays unseen until the flying mark lands.
    case handingOff

    var releasesEntrance: Bool { self != .holding }
    var hidesHeaderArt: Bool { self != .none }
}

nonisolated enum PaywallArrivalRoute: Equatable, Sendable {
    case setup
    case paywall
    case elsewhere
}

nonisolated struct PaywallArrivalInput: Equatable, Sendable {
    var route: PaywallArrivalRoute
    /// The launch overlay is gone, and Reduce Motion and VoiceOver are off.
    var allowsMotion: Bool
    var isInBackground: Bool
}

nonisolated enum PaywallArrivalClock: Equatable, Sendable {
    case running(since: Date)
    case stopped(at: TimeInterval)

    func time(at now: Date) -> TimeInterval {
        switch self {
        case let .running(start): now.timeIntervalSince(start)
        case let .stopped(time): time
        }
    }

    var isRunning: Bool {
        if case .running = self { true } else { false }
    }
}

nonisolated struct PaywallArrivalRun: Equatable, Sendable {
    let id: UUID
    let clock: PaywallArrivalClock
}

nonisolated enum PaywallArrivalEnd: Equatable, Sendable {
    case landed
    case skipped
    case routeLeft
    case backgrounded

    var stopsEffects: Bool { self != .landed }

    var fadesOverlay: Bool { self == .skipped || self == .routeLeft }
}

nonisolated enum PaywallArrivalState: Equatable, Sendable {
    case idle
    case armed
    case playing(PaywallArrivalRun)
    case handingOff(PaywallArrivalRun)

    enum Effect: Equatable, Sendable {
        case start
        case end(PaywallArrivalEnd)
    }

    struct Transition: Equatable, Sendable {
        var next: PaywallArrivalState
        var effect: Effect?
    }

    var cue: PaywallArrivalCue {
        switch self {
        case .idle: .none
        case .armed, .playing: .holding
        case .handingOff: .handingOff
        }
    }

    var run: PaywallArrivalRun? {
        switch self {
        case .idle, .armed: nil
        case let .playing(run), let .handingOff(run): run
        }
    }

    var takesTouches: Bool {
        if case let .playing(run) = self { run.clock.isRunning } else { false }
    }

    func observed(_ input: PaywallArrivalInput, starting run: PaywallArrivalRun) -> Transition {
        let transition: Transition? = switch self {
        case .idle: input.route == .setup && input.allowsMotion ? Transition(next: .armed) : nil
        case .armed: Self.armedObserved(input, starting: run)
        case .playing, .handingOff: runObserved(input)
        }
        return transition ?? Transition(next: self)
    }

    private static func armedObserved(_ input: PaywallArrivalInput, starting run: PaywallArrivalRun) -> Transition? {
        switch input.route {
        case .setup:
            if input.allowsMotion { nil } else { Transition(next: .idle) }
        case .paywall:
            if input.allowsMotion, !input.isInBackground {
                Transition(next: .playing(run), effect: .start)
            } else {
                Transition(next: .idle)
            }
        case .elsewhere:
            Transition(next: .idle)
        }
    }

    private func runObserved(_ input: PaywallArrivalInput) -> Transition? {
        if input.route != .paywall {
            return Transition(next: .idle, effect: .end(.routeLeft))
        }
        if input.isInBackground {
            return Transition(next: .idle, effect: .end(.backgrounded))
        }
        if case .playing = self, !input.allowsMotion {
            return Transition(next: .idle, effect: .end(.skipped))
        }
        return nil
    }
}

/// The root owns one, feeds it with `observe(_:)` and mounts it with `paywallArrivalStage(_:)`.
/// Every call is safe to repeat, and every path out of a run ends in `idle`, so the paywall is
/// never left held.
@MainActor
@Observable
final class PaywallArrivalPlayer {
    private(set) var state: PaywallArrivalState = .idle

    @ObservationIgnored private var script: Task<Void, Never>?
    @ObservationIgnored private var haptics: PaeoniaHapticPlayback?

    isolated deinit {
        script?.cancel()
        haptics?.stop()
    }

    var cue: PaywallArrivalCue { state.cue }
    var run: PaywallArrivalRun? { state.run }
    var takesTouches: Bool { state.takesTouches }

    func observe(_ input: PaywallArrivalInput) {
        let run = PaywallArrivalRun(id: UUID(), clock: .running(since: .now))
        let transition = state.observed(input, starting: run)
        switch transition.effect {
        case nil:
            if transition.next != state {
                state = transition.next
                if transition.next == .armed {
                    // One serial queue loads every sound, so loading now keeps the arrival's
                    // file from queueing behind the rest when its first frame plays.
                    GameSoundPlayer.shared.prepare()
                }
            }
        case .start:
            state = transition.next
            play(run)
        case let .end(reason):
            end(reason)
        }
    }

    func showStill(at time: TimeInterval) {
        guard state.run == nil else { return }
        let run = PaywallArrivalRun(id: UUID(), clock: .stopped(at: time))
        switch PaywallArrivalPhase.at(time) {
        case .playing: state = .playing(run)
        case .handingOff: state = .handingOff(run)
        case .landed: state = .idle
        }
    }

    func skip() {
        guard state.takesTouches else { return }
        end(.skipped)
    }

    private func play(_ run: PaywallArrivalRun) {
        guard case let .running(start) = run.clock else { return }
        script?.cancel()
        // Not from the task below, which waits for the main actor while the paywall lays out.
        haptics = PaeoniaHaptics.paywallArrival(PaywallArrivalScore.haptics)
        GameSound.arrival.play(in: .app)
        script = Task { [weak self] in
            for (time, event) in PaywallArrivalEvent.schedule {
                let wait = start.addingTimeInterval(time).timeIntervalSinceNow
                if wait > 0 {
                    try? await Task.sleep(for: .seconds(wait))
                }
                guard !Task.isCancelled, let self, self.state.run?.id == run.id else { return }
                self.perform(event, of: run)
            }
        }
    }

    private func perform(_ event: PaywallArrivalEvent, of run: PaywallArrivalRun) {
        switch event {
        case .handOff:
            state = .handingOff(run)
        case .land:
            end(.landed)
        }
    }

    private func end(_ reason: PaywallArrivalEnd) {
        guard state != .idle else { return }
        script?.cancel()
        script = nil
        if reason.stopsEffects {
            haptics?.stop()
            GameSound.arrival.stop()
        }
        haptics = nil
        if reason.fadesOverlay {
            withAnimation(PaeoniaMotion.easeOut(duration: PaeoniaMotion.motionDefault)) {
                state = .idle
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                state = .idle
            }
        }
    }
}
