import SwiftUI

extension View {
    /// Shows or hides a part of the call's controls with the rest (`CallScreen`).
    func callHUD(isShown: Bool) -> some View {
        modifier(CallHUDVisibility(isShown: isShown))
    }
}

/// Hidden controls keep their place, so nothing moves when they come back. Once they have faded out their glass
/// goes too (`PaeoniaGlassMode.off`), because glass nobody sees can still sample the video under it.
private struct CallHUDVisibility: ViewModifier {
    let isShown: Bool

    @State private var hasFaded = false

    func body(content: Content) -> some View {
        content
            .transformEnvironment(\.paeoniaGlassMode) { mode in
                if !isShown, hasFaded { mode = .off }
            }
            .opacity(isShown ? 1 : 0)
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
            .task(id: isShown) {
                hasFaded = false
                guard !isShown else { return }
                do {
                    try await Task.sleep(for: .seconds(2 * PaeoniaMotion.callOverlayDuration))
                } catch {
                    return
                }
                hasFaded = true
            }
    }
}
