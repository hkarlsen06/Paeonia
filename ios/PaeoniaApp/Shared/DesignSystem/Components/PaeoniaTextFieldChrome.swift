import SwiftUI

/// Where a text field sits, which decides the box around it.
package enum PaeoniaTextFieldPlacement {
    /// A standalone field. A common radius keeps title and note fields aligned.
    case screen
    /// Inside a card, so its corners follow the card's.
    case card
    /// In a composer that draws the surface, so the field draws no box.
    case embedded
}

extension View {
    /// The box around a text field. The text field only takes taps on its lines of text, so
    /// a one-line field is about 22 points tall. A tap elsewhere in the box, or within 44
    /// points for an embedded field, calls `focus`. The tap sits behind the field, so a tap
    /// on the text still places the caret.
    @ViewBuilder
    package func paeoniaTextFieldChrome(
        isFocused: Bool,
        accent: Color = .paeoniaAccentPrimary,
        placement: PaeoniaTextFieldPlacement = .screen,
        focus: @escaping () -> Void
    ) -> some View {
        switch placement {
        case .embedded:
            frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .tint(accent)
                .background {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(perform: focus)
                }
        case .screen, .card:
            let radius = placement == .screen
                ? PaeoniaRadius.radius20
                : PaeoniaRadius.standard - PaeoniaSpacing.cardContentPadding
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            padding(PaeoniaSpacing.cardContentPadding)
                .tint(accent)
                .background {
                    shape.fill(.paeoniaBackgroundSecondary)
                        .onTapGesture(perform: focus)
                }
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(
                        isFocused ? accent : .paeoniaBorder,
                        lineWidth: isFocused ? PaeoniaRadius.strokeEmphasis : PaeoniaRadius.strokeDefault
                    )
                    .animation(PaeoniaMotion.buttonPress, value: isFocused)
                    .allowsHitTesting(false)
                }
        }
    }
}

extension TextField where Label == Text {
    /// UIKit's default placeholder fades into the plum surface. Keep the same name
    /// for accessibility after the person starts typing.
    package init(paeoniaPrompt prompt: LocalizedStringResource, text: Binding<String>) {
        self.init(text: text, prompt: Text(prompt).foregroundStyle(.paeoniaTextTertiary)) {
            Text(prompt)
        }
    }
}
