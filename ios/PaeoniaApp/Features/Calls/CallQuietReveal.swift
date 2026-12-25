import SwiftUI

/// Which buttons the quiet screen shows, and where it draws itself this minute.
///
/// A touch beside the wide button brings the call's ordinary buttons back for a few seconds.
@MainActor
@Observable
final class CallQuietReveal {
    private(set) var showsButtons = false
    /// The buttons take no touch as they take each other's place, so the second tap of a double-tap can't hang up, and
    /// a finger on its way to End can't turn the microphone on. The touch counts as one beside them.
    private(set) var takesTouches = true
    /// How far the picture and the wide button stand from their places, so the screen doesn't burn in over an evening.
    private(set) var drift: CGFloat = 0
    /// The buttons stay while the ••• menu is open.
    var isHeld = false {
        didSet { if !isHeld, showsButtons { show() } }
    }

    @ObservationIgnored private var pause: Task<Void, Never>?

    private static let arrives = Duration.seconds(0.4)
    private static let shown = Duration.seconds(5)
    private static let places: [CGFloat] = [0, -3, 2, -5, 4, -2, 5, -4, 3]

    func show() {
        if !showsButtons { (showsButtons, takesTouches) = (true, false) }
        settle(thenRest: true)
    }

    /// The wide button takes their place, also as the quiet screen comes or goes.
    func rest() {
        (showsButtons, takesTouches) = (false, false)
        settle(thenRest: false)
    }

    private func settle(thenRest rests: Bool) {
        pause?.cancel()
        pause = Task { [weak self] in
            try? await Task.sleep(for: Self.arrives)
            guard !Task.isCancelled else { return }
            self?.takesTouches = true
            guard rests else { return }
            try? await Task.sleep(for: Self.shown)
            guard !Task.isCancelled, let self, !isHeld else { return }
            rest()
        }
    }

    /// Moves everything a few points up or down each minute, so its edges stay in line with the buttons' at the top.
    func keepDrifting() async {
        var minute = 0
        while !Task.isCancelled {
            drift = Self.places[minute % Self.places.count]
            minute += 1
            try? await Task.sleep(for: .seconds(60))
        }
        drift = 0
    }
}

/// Runs `CallQuietReveal` while the quiet screen shows, and keeps the phone awake for it. The person can lock the phone
/// themselves, and the call goes on.
struct CallQuietKeeper: ViewModifier {
    let session: CallSession
    let reveal: CallQuietReveal
    let isMenuOpen: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        let isShown = session.showsQuiet
        content
            .animation(PaeoniaMotion.standardCurve(duration: 6), value: reveal.drift)
            .animation(PaeoniaMotion.easeOut(duration: 0.25), value: reveal.showsButtons)
            .onChange(of: isShown) { reveal.rest() }
            .onChange(of: isMenuOpen) { _, isOpen in reveal.isHeld = isOpen }
            .task(id: isShown && scenePhase == .active && !reduceMotion) {
                guard isShown, scenePhase == .active, !reduceMotion else { return }
                await reveal.keepDrifting()
            }
            .keepsScreenAwake(isShown)
    }
}
