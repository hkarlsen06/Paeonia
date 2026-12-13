import SwiftUI

// Coordination between the cold-launch overlay (`LaunchExperienceView`, mounted in
// `RootView`) and the first app surface it uncovers. The overlay fades out over the
// surface. These are the cues the content reads to animate itself in.

extension EnvironmentValues {
    /// Flips true when the cold-launch overlay starts to fade, cueing the first app
    /// surface to animate its content in (see `View.launchEntrance(order:)`). The Home
    /// map's intro and flame sweep start here too, so they play where the person can
    /// see them. Defaults to true so content outside the cold launch (tab switches,
    /// previews) shows at once.
    @Entry var launchContentRevealed = true

    /// True once the cold-launch intro has fully finished: the overlay has faded and
    /// the Home map's flight (`LaunchMapFlight`) has landed. Launch-adjacent moments
    /// and loads that shouldn't compete with the intro (e.g. streak celebrations)
    /// wait on this. Defaults to true so anything outside the cold launch behaves normally.
    @Entry var launchIntroComplete = true

    /// True while the cold-launch overlay still covers the app or fades over it. The tabs
    /// that mount under it keep their own copy of the launch screen for up to a second, while
    /// today's question may still open in Home's place (`LaunchScreenHold`). Defaults to
    /// false outside the cold launch.
    @Entry var launchOverlayShowing = false
}

/// Whether the Home map is waiting for or playing its intro flight. The root counts
/// the flight as part of the launch intro, so the work that waits for the intro does
/// not take frames from it.
@Observable
final class LaunchMapFlight {
    var isPlaying = false
}

extension View {
    /// Animates this view in as part of the cold-launch reveal: it starts lifted and
    /// hidden, then drops into place with a soft bounce once the intro cues the content
    /// (`launchContentRevealed`). `order` staggers the cascade top-to-bottom (0 first),
    /// so the surface fills in from the top down. Outside the cold launch the content is
    /// simply shown, with no animation.
    func launchEntrance(order: Int) -> some View {
        modifier(LaunchEntranceModifier(order: order))
    }

    /// The same lifted drop-in cascade as `launchEntrance(order:)`, but cued by the
    /// screen's own first appearance — for screens the user reaches mid-session, like
    /// the profile setup screen right after signing in. During a cold launch it still
    /// waits for the intro's content cue, so both paths feel identical. A screen
    /// whose content is still loading can hold the drop with `isReady`. Once true,
    /// it must stay true.
    func screenEntrance(order: Int, isReady: Bool = true) -> some View {
        launchEntrance(order: order)
            .screenEntranceGroup(isReady: isReady)
    }

    /// Keep the first layout cue on the screen when its children move between a fixed
    /// layout and a scroll view. Each child uses launchEntrance for its place in the cascade.
    func screenEntranceGroup(isReady: Bool = true) -> some View {
        modifier(ScreenEntranceGroup(isReady: isReady))
    }
}

private extension View {
    /// The drop itself. The entrance animates only this opacity and offset. An
    /// `.animation(_:value:)` here would also animate every layout change that lands
    /// in the same update, and a screen's first real layout lands in the update that
    /// starts its entrance, so each element would glide from where the empty first
    /// pass put it, each with its own delay, and the screen would grow out of a corner.
    func entranceDrop(revealed: Bool, order: Int, reduceMotion: Bool) -> some View {
        animation(PaeoniaMotion.entrance(order: order, reduceMotion: reduceMotion)) {
            $0
                .opacity(revealed ? 1 : 0)
                .offset(y: revealed || reduceMotion ? 0 : -PaeoniaMotion.entranceRise)
        }
    }
}

private struct LaunchEntranceModifier: ViewModifier {
    let order: Int

    @Environment(\.launchContentRevealed) private var revealed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            // Moves the subtree as one, so views inserted mid-drop (like plan prices
            // arriving from the App Store) drop with it instead of appearing at the end spot.
            .geometryGroup()
            .entranceDrop(revealed: revealed, order: order, reduceMotion: reduceMotion)
    }
}

private struct ScreenEntranceGroup: ViewModifier {
    let isReady: Bool

    @Environment(\.launchContentRevealed) private var launchRevealed
    @State private var isLaidOut = false

    /// During a cold launch the intro's cue gates the drop-in; mid-session the first
    /// layout with a real size does, so the cascade plays right as the screen arrives.
    /// A new screen's first layout pass can have zero width. Dropping in during that
    /// pass would animate the content and its place on screen from the empty size.
    private var revealed: Bool {
        isLaidOut && launchRevealed && isReady
    }

    func body(content: Content) -> some View {
        content
            .environment(\.launchContentRevealed, revealed)
            .onGeometryChange(for: Bool.self) { $0.size.width > 0 } action: { hasWidth in
                if hasWidth {
                    isLaidOut = true
                }
            }
    }
}
