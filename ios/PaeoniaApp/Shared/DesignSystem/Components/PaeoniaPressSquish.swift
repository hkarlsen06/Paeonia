import SwiftUI

/// A button whose sticker art squashes under the finger, like the heart on Home
/// (`GlossyHeart`). The style only passes the press down. The part that squashes says so with
/// `squishesWhenPressed(anchor:)`, so a row's text stays still while its picture gives.
/// Apply it with `.buttonStyle(.paeoniaSquish)`.
package struct PaeoniaSquishButtonStyle: ButtonStyle {
    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.paeoniaSquishIsPressed, configuration.isPressed)
    }
}

extension ButtonStyle where Self == PaeoniaSquishButtonStyle {
    package static var paeoniaSquish: PaeoniaSquishButtonStyle { PaeoniaSquishButtonStyle() }
}

extension EnvironmentValues {
    @Entry var paeoniaSquishIsPressed = false
}

extension View {
    /// Squashes wide and short while a `.paeoniaSquish` button around it is pressed, and
    /// springs back past its shape when the finger lifts. `anchor` is where it rests, the
    /// bottom for something that stands on the card.
    package func squishesWhenPressed(anchor: UnitPoint = .bottom) -> some View {
        modifier(PaeoniaPressSquish(anchor: anchor))
    }
}

private struct PaeoniaPressSquish: ViewModifier {
    let anchor: UnitPoint

    @Environment(\.paeoniaSquishIsPressed) private var isPressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let pressed = isPressed && !reduceMotion
        let response = isPressed ? PaeoniaMotion.pressDown : PaeoniaMotion.squishRelease
        content
            .animation(reduceMotion ? nil : response) {
                $0.scaleEffect(x: pressed ? 1.06 : 1, y: pressed ? 0.92 : 1, anchor: anchor)
            }
            .animation(PaeoniaMotion.pressDown) {
                $0.opacity(isPressed && reduceMotion ? 0.72 : 1)
            }
    }
}
