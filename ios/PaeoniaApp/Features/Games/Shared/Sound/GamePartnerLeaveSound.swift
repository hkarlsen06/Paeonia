import SwiftUI

extension View {
    /// Plays the falling `GameSound.leave` when the partner leaves the game while this screen is
    /// open. Their arrival plays the rising `GameSound.nudge`.
    func gamePartnerLeaveSound(isHere: Bool) -> some View {
        onChange(of: isHere) { wasHere, isHere in
            if wasHere, !isHere {
                GameSound.leave.play()
            }
        }
    }
}
