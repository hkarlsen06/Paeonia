import SwiftUI

extension View {
    package func paeoniaPressFeedback(_ isPressed: Bool, scale: CGFloat = 0.98) -> some View {
        modifier(PaeoniaPressFeedback(isPressed: isPressed, scale: scale))
    }
}

private struct PaeoniaPressFeedback: ViewModifier {
    let isPressed: Bool
    let scale: CGFloat

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let pressed = isPressed && isEnabled
        let response = pressed ? PaeoniaMotion.pressDown : PaeoniaMotion.pressRelease
        // Scope the spring to the transform. A label or a live score can change during a press.
        content
            .animation(reduceMotion ? nil : response) {
                $0.scaleEffect(pressed && !reduceMotion ? scale : 1)
            }
            .animation(PaeoniaMotion.pressDown) {
                $0.opacity(pressed && reduceMotion ? 0.72 : 1)
            }
    }
}

/// Press feel for a tappable card or row. The label shrinks a little while a finger is down
/// and springs back. Under Reduce Motion it stays the same size and dims instead. There is no
/// haptic, since a finger resting on a card before a scroll would fire it. The style adds no
/// background, so the card keeps its own look. Apply it with `.buttonStyle(.paeoniaPressableCard)`.
package struct PaeoniaPressableCardStyle: ButtonStyle {
    private let pressedScale: CGFloat

    package init(pressedScale: CGFloat = 0.98) {
        self.pressedScale = pressedScale
    }

    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .paeoniaPressFeedback(configuration.isPressed, scale: pressedScale)
    }
}

extension ButtonStyle where Self == PaeoniaPressableCardStyle {
    package static var paeoniaPressableCard: PaeoniaPressableCardStyle { PaeoniaPressableCardStyle() }

    /// For a row inside a card, which has less to shrink than a whole card.
    package static var paeoniaPressableRow: PaeoniaPressableCardStyle { PaeoniaPressableCardStyle(pressedScale: 0.99) }

    package static var paeoniaPressableIcon: PaeoniaPressableCardStyle { PaeoniaPressableCardStyle(pressedScale: 0.95) }
}
