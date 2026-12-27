import SwiftUI

extension PresencePillLayer {
    struct AvatarLayout {
        let placement: CallBubblePlacement
        /// Where the tab may go, clear of the cover that is up.
        var tabPlacement: CallBubblePlacement
        /// The tab's height before it makes way for anything.
        var tabStart: CGFloat
        var position: PartnerPosition
        let anchor: PartnerPosition
        /// The screen lends the avatar the place of the partner's own picture.
        var standsInPicture = false

        // Move the compact face within the layout, leaving the coordinate
        // space that the buttons and readings appear in stationary.
        var insets: EdgeInsets {
            let dx = position.center.x - anchor.center.x
            let dy = position.center.y - anchor.center.y
            return EdgeInsets(top: dy, leading: dx, bottom: -dy, trailing: -dx)
        }
    }

    /// Tucked away, the avatar waits just past its edge, so it slides out of and back into the side of
    /// the screen, and comes out with a pull on the tab.
    func avatar(_ status: PresencePillStatus, in layout: AvatarLayout) -> some View {
        pill(status, in: layout)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(model.mode.isExpanded ? .isModal : [])
            .accessibilityHidden(true, isEnabled: isTucked)
            .accessibilityAction(.escape) {
                model.mode.isExpanded ? model.collapse() : model.clearNotice()
            }
            // Into the partner's picture and out of it the avatar fades. On its way across the screen it
            // would pass over what stands beside the picture. The two photos would also pull at each
            // other, as the parts of a call do.
            .environment(\.callMorph, layout.standsInPicture ? nil : callMorph)
            .id(layout.standsInPicture)
            .transition(.opacity.animation(PaeoniaMotion.stateChange))
    }
}
