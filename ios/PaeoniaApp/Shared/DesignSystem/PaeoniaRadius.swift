import SwiftUI

/// The app's corners, named by what they are for. Pick the role, never a number.
///
/// A real thing, such as an envelope, a letter, a board, a game piece or the drawing canvas, keeps its own shape.
package nonisolated enum PaeoniaRadius {
    /// A card, whether it is tall, a tile in a grid or a single row. Also a text field, a chat bubble and a photo or
    /// map that stands on its own.
    package static let card: CGFloat = 20
    /// What sits inside a card or a row, such as its photo, a field or a smaller box. Also a small picture anywhere,
    /// such as a thumbnail over the keyboard.
    package static let inside: CGFloat = 8
    /// Paper that someone writes on, such as today's note.
    package static let paper: CGFloat = 12
    /// A panel that slides in over the screen, on the corners that face it.
    package static let panel: CGFloat = 28
    /// A button. One line of text makes it a pill, and a longer one keeps the same ends.
    package static let button: CGFloat = 31
    /// A small label or badge that isn't 44 points tall. One line makes it a pill.
    package static let chip: CGFloat = 16
    /// The message field under a chat, and the voice bar in its place. One line makes it a pill.
    package static let composer: CGFloat = 24

    // For real things. Onboarding, the encryption screens and the banner also use them for the roles above, until
    // they move over.
    package static let radius8: CGFloat = 8
    package static let radius12: CGFloat = 12
    package static let radius16: CGFloat = 16
    package static let radius20: CGFloat = 20
    package static let radius24: CGFloat = 24
    package static let radius28: CGFloat = 28
    package static let standard: CGFloat = 31

    package static let strokeHairline: CGFloat = 0.5
    package static let strokeDefault: CGFloat = 1
    package static let strokeEmphasis: CGFloat = 1.5

    /// How far a label sits inside the side of the rounded container above or below it. The corner curves away from
    /// the side, so a label on the same line looks as if it hangs outside.
    package static func labelInset(over radius: CGFloat = card) -> CGFloat {
        radius / .pi
    }
}

extension View {
    /// Brings a label in over a rounded container. Use it when no other text on the page starts at the margin.
    package func paeoniaLabelInset(over radius: CGFloat = PaeoniaRadius.card) -> some View {
        padding(.horizontal, PaeoniaRadius.labelInset(over: radius))
    }

    /// Moves a rounded container out into the page's margins, so a title, a label and other text all start on one
    /// line. Every container on the page takes the same radius, whatever its own is, so their sides line up.
    package func paeoniaMarginOffset(radius: CGFloat = PaeoniaRadius.card) -> some View {
        padding(.horizontal, -PaeoniaRadius.labelInset(over: radius))
    }
}
