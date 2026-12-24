import SwiftUI

package nonisolated enum PaeoniaRadius {
    package static let radius8: CGFloat = 8
    package static let radius12: CGFloat = 12
    package static let radius16: CGFloat = 16
    package static let radius20: CGFloat = 20
    package static let radius24: CGFloat = 24
    package static let radius28: CGFloat = 28
    /// The corners of every card, full-width button and text field, the same as the tab bar's.
    /// The bar is a 62 pt capsule, 20 pt in from the screen's sides like the cards, so a card
    /// that meets its top edge shares its outline. A 52 pt button and a one-line text field
    /// become capsules. Smaller things, such as thumbnails and chips, keep smaller corners.
    package static let standard: CGFloat = 31

    package static let strokeHairline: CGFloat = 0.5
    package static let strokeDefault: CGFloat = 1
    package static let strokeEmphasis: CGFloat = 1.5
}
