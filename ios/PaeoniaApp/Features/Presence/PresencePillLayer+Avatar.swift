import SwiftUI

extension PresencePillLayer {
    struct AvatarLayout {
        let placement: CallBubblePlacement
        /// Where the tab may go, clear of the cover that is up.
        var tabPlacement: CallBubblePlacement
        /// The tab's height before it makes way for anything.
        var tabStart: CGFloat
        /// The cover under the tab is closing or not measured yet, so the tab stays where it is.
        var holdsTab = false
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

    /// Tucked away by the person, the avatar waits just past its edge, so it slides out of and back into the
    /// side of the screen, and comes out with a pull on the tab. For a cover it turns into the tab on the way.
    func avatar(_ status: PresencePillStatus, in layout: AvatarLayout) -> some View {
        let isTab = model.isTuckedByCover && tuckedEdge != nil && tabHold?.isCarrying != true
        return pill(status, in: layout)
            .animation(isTab && !reduceMotion ? Self.tabFade.delay(Self.tabTurnDelay) : Self.tabFade) {
                $0.opacity(isTab ? 0 : 1)
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(model.mode.isExpanded ? .isModal : [])
            .accessibilityHidden(true, isEnabled: isTucked)
            .accessibilityAction(.escape) {
                model.mode.isExpanded ? model.collapse() : model.clearNotice()
            }
            // Into the partner's picture and out of it the avatar fades. On its way across the screen it
            // would pass over what stands beside the picture. The two photos would also pull at each
            // other, as the parts of a call do.
            .environment(\.callMorph, layout.standsInPicture || reduceMotion ? nil : callMorph)
            .id(AvatarPlace(
                isPicture: layout.standsInPicture, cover: reduceMotion ? layout.placement.layout.coverID : nil))
            .transition(.opacity.animation(PaeoniaMotion.stateChange))
    }

    /// Where the avatar is another view, which fades in as the one it takes over from fades out. With Reduce
    /// Motion that goes for each cover it stands in too, since it can't glide there.
    private struct AvatarPlace: Hashable {
        let isPicture: Bool
        let cover: PartnerOverlayLayout.Visit?
    }
}
