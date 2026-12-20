import CoreHaptics
import OSLog

/// Plays a Core Haptics pattern: taps and buzzes at set times, with curves, for a haptic that
/// must follow an animation or a sound to the millisecond. `PaeoniaHaptics` plays single taps
/// with UIKit's feedback generators.
enum PaeoniaHapticPattern {
    private static var engine: CHHapticEngine?
    private static var isEngineStarted = false
    private static let logger = Logger(subsystem: "no.paeonia.app", category: "Haptics")

    /// Returns the player, so a pattern can stop early when its animation does.
    @discardableResult
    static func play(
        _ events: [CHHapticEvent], curves: [CHHapticParameterCurve] = []
    ) -> (any CHHapticPatternPlayer)? {
        playPlayback(events, curves: curves)?.player
    }

    private static func playPlayback(
        _ events: [CHHapticEvent], curves: [CHHapticParameterCurve] = []
    ) -> PaeoniaHapticPlayback? {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return nil }
        do {
            let engine = try engine ?? makeEngine()
            let pattern = try CHHapticPattern(events: events, parameterCurves: curves)
            let player = try engine.makePlayer(with: pattern)
            let playback = PaeoniaHapticPlayback(player)
            if isEngineStarted {
                do {
                    try player.start(atTime: CHHapticTimeImmediate)
                } catch {
                    // Auto-shutdown can beat `stoppedHandler`'s MainActor hop; restart asynchronously.
                    isEngineStarted = false
                    startEngineAndPlay(engine, playback: playback)
                }
            } else {
                // Start asynchronously so the main thread never blocks synchronously on `hapticsd`
                // on frame 0 of an animation after CoreHaptics auto-shutdown.
                startEngineAndPlay(engine, playback: playback)
            }
            return playback
        } catch {
            isEngineStarted = false
            logger.error("haptic pattern did not play: \(error.logDescription, privacy: .public)")
            return nil
        }
    }

    private static func startEngineAndPlay(_ engine: CHHapticEngine, playback: PaeoniaHapticPlayback) {
        engine.start { error in
            Task { @MainActor in
                guard error == nil else {
                    isEngineStarted = false
                    if let error {
                        logger.error("haptic engine did not start: \(error.logDescription, privacy: .public)")
                    }
                    return
                }
                isEngineStarted = true
                playback.startIfNotStopped()
            }
        }
    }

    static func play(cues: [PaeoniaHapticCue]) -> PaeoniaHapticPlayback? {
        var events: [CHHapticEvent] = []
        var curves: [CHHapticParameterCurve] = []
        for cue in cues {
            switch cue {
            case let .tap(time, intensity, sharpness):
                events.append(.tap(at: time, intensity: intensity, sharpness: sharpness))
            case let .rise(span, peak, sharpness):
                let duration = span.upperBound - span.lowerBound
                events.append(.buzz(at: span.lowerBound, duration: duration, intensity: peak, sharpness: sharpness))
                // The intensity control scales every event in the pattern and keeps its last
                // value, so the curve ends at 1 and the taps after the rise play at full strength.
                curves.append(
                    CHHapticParameterCurve(
                        parameterID: .hapticIntensityControl,
                        controlPoints: [
                            .init(relativeTime: 0, value: 0),
                            .init(relativeTime: duration, value: 1),
                        ],
                        relativeTime: span.lowerBound
                    )
                )
            }
        }
        return playPlayback(events, curves: curves)
    }

    private static func makeEngine() throws -> CHHapticEngine {
        let engine = try CHHapticEngine()
        engine.playsHapticsOnly = true
        engine.isAutoShutdownEnabled = true
        engine.stoppedHandler = { _ in
            Task { @MainActor in isEngineStarted = false }
        }
        engine.resetHandler = {
            Task { @MainActor in isEngineStarted = false }
        }
        self.engine = engine
        isEngineStarted = false
        return engine
    }
}

final class PaeoniaHapticPlayback {
    fileprivate var player: (any CHHapticPatternPlayer)?
    private var isStopped = false

    init(_ player: any CHHapticPatternPlayer) {
        self.player = player
    }

    fileprivate func startIfNotStopped() {
        guard !isStopped else { return }
        try? player?.start(atTime: CHHapticTimeImmediate)
    }

    /// Safe to call again, and after the pattern has ended.
    func stop() {
        isStopped = true
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
    }
}

extension CHHapticEvent {
    /// A tap `time` seconds into the pattern.
    static func tap(at time: TimeInterval, intensity: Float = 1, sharpness: Float) -> CHHapticEvent {
        CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
            ],
            relativeTime: time
        )
    }

    /// A buzz from `time` seconds into the pattern, for `duration` seconds.
    static func buzz(
        at time: TimeInterval, duration: TimeInterval, intensity: Float = 1, sharpness: Float
    ) -> CHHapticEvent {
        CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
            ],
            relativeTime: time,
            duration: duration
        )
    }
}
