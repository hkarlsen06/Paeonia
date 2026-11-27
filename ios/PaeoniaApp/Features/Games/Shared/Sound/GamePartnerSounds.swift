import SwiftUI

extension View {
    /// Plays the rising `GameSound.nudge` with a tap when the partner comes into the game while this
    /// screen is open, and the falling `GameSound.leave` when they go. `tapsOnArrival` is false while
    /// the tap would disturb, such as during a stroke.
    func gamePartnerSounds(isHere: Bool, tapsOnArrival: Bool = true) -> some View {
        onChange(of: isHere) { wasHere, isHere in
            if !wasHere, isHere {
                if tapsOnArrival { PaeoniaHaptics.partnerDrawingReceived() }
                GameSound.playPartnerPresence(isHere: true)
            } else if wasHere, !isHere {
                GameSound.playPartnerPresence(isHere: false)
            }
        }
    }
}

extension GameSound {
    /// The partner came into the game or left it. Only a hint, so it plays far below the
    /// `nudge` of a turn.
    static func playPartnerPresence(isHere: Bool) {
        (isHere ? GameSound.nudge : .leave).play(level: .hint)
    }
}
