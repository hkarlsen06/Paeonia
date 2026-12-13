import SwiftUI

extension View {
    /// Shows or hides a part of the call's controls with the rest (`CallScreen`).
    func callHUD(isShown: Bool) -> some View {
        modifier(CallHUDVisibility(isShown: isShown))
    }
}

/// Hidden controls keep their place, so nothing moves when they come back.
private struct CallHUDVisibility: ViewModifier {
    let isShown: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .allowsHitTesting(isShown)
            .accessibilityHidden(true, isEnabled: !isShown)
    }
}
