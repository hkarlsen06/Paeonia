import SwiftUI
import UIKit

/// Keeps the phone from dimming and locking while someone watches without touching the screen:
/// a video call, the partner drawing live, a live game.
///
/// Several screens can ask at once, such as a call over a game, so each asks under its own
/// `Holder` and the screen may sleep again only when none is left.
@MainActor
enum PaeoniaScreenAwake {
    struct Holder: Hashable {
        fileprivate let id: String

        static let call = Holder(id: "call")
        static let voiceAtEar = Holder(id: "voiceAtEar")

        fileprivate static func view() -> Holder {
            Holder(id: UUID().uuidString)
        }
    }

    private static var holders: Set<Holder> = []

    static func set(_ isAwake: Bool, for holder: Holder) {
        if isAwake {
            holders.insert(holder)
        } else {
            holders.remove(holder)
        }
        let keepsAwake = !holders.isEmpty
        if UIApplication.shared.isIdleTimerDisabled != keepsAwake {
            UIApplication.shared.isIdleTimerDisabled = keepsAwake
        }
    }
}

extension View {
    /// Keeps the screen awake while this view is on screen and `isActive` is true.
    func keepsScreenAwake(_ isActive: Bool = true) -> some View {
        modifier(ScreenAwakeModifier(isActive: isActive))
    }
}

private struct ScreenAwakeModifier: ViewModifier {
    let isActive: Bool
    @State private var holder = PaeoniaScreenAwake.Holder.view()

    func body(content: Content) -> some View {
        content
            .onAppear { PaeoniaScreenAwake.set(isActive, for: holder) }
            .onChange(of: isActive) { _, isActive in PaeoniaScreenAwake.set(isActive, for: holder) }
            .onDisappear { PaeoniaScreenAwake.set(false, for: holder) }
    }
}
