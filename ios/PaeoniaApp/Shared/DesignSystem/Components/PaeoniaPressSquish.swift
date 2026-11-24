import SwiftUI

/// A button whose sticker art squashes under the finger, like the heart on Home
/// (`GlossyHeart`). The style only passes the press down. The part that squashes says so with
/// `squishesWhenPressed(anchor:)`, so a row's text stays still while its picture gives.
/// Apply it with `.buttonStyle(.paeoniaSquish)`.
struct PaeoniaSquishButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.paeoniaSquishIsPressed, configuration.isPressed)
    }
}

extension ButtonStyle where Self == PaeoniaSquishButtonStyle {
    static var paeoniaSquish: PaeoniaSquishButtonStyle { PaeoniaSquishButtonStyle() }
}

extension EnvironmentValues {
    @Entry var paeoniaSquishIsPressed = false
}

extension View {
    /// Squashes wide and short while a `.paeoniaSquish` button around it is pressed, and
    /// springs back past its shape when the finger lifts. `anchor` is where it rests, the
    /// bottom for something that stands on the card.
    func squishesWhenPressed(anchor: UnitPoint = .bottom) -> some View {
        modifier(PaeoniaPressSquish(anchor: anchor))
    }
}

private struct PaeoniaPressSquish: ViewModifier {
    let anchor: UnitPoint

    @Environment(\.paeoniaSquishIsPressed) private var isPressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            // Still answers the finger, as the plain style's dimming did.
            content.opacity(isPressed ? 0.6 : 1)
        } else {
            content.animation(isPressed ? PaeoniaMotion.buttonPress : PaeoniaMotion.squishRelease) {
                $0.scaleEffect(x: isPressed ? 1.08 : 1, y: isPressed ? 0.9 : 1, anchor: anchor)
            }
        }
    }
}
