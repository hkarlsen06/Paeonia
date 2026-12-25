import SwiftUI

/// The haptics and sounds of a guess reveal in Consensio and Guess my spot, injected so tests can record them.
struct GameVerdictHaptics {
    /// A build-up pulse, a distance step or a point counting up.
    var tick: @MainActor (CGFloat) -> Void
    /// The answer lands, as a marker in the line or a pin on the map.
    var landed: @MainActor () -> Void
    var spotOn: @MainActor () -> Void
    var close: @MainActor () -> Void
    var far: @MainActor () -> Void

    static let live = Self(
        tick: { intensity in
            PaeoniaHaptics.streakTick(intensity: intensity)
            GameSound.tick.play(intensity: intensity + 0.1)
        },
        landed: {
            PaeoniaHaptics.answerRevealed()
            GameSound.chime.play()
        },
        spotOn: {
            PaeoniaHaptics.streakCelebrated()
            GameSound.win.play()
        },
        close: {
            PaeoniaHaptics.streakContinued()
            GameSound.bonus.play()
        },
        far: {
            PaeoniaHaptics.partnerDrawingReceived()
            GameSound.soft.play()
        }
    )
}
