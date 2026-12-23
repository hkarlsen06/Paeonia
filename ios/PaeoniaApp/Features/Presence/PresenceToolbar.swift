import SwiftUI

/// Draw the cached face with the bar until the floating window takes over.
/// Only the live avatar has gestures, an accessibility element and activity.
struct PresenceToolbarSlot: View {
    @Environment(\.callBubbleSource) private var overlay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.clear
            .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
            .overlay {
                if let overlay, overlay.shownLayer == .hidden {
                    PresenceAvatar(overlay: overlay, isAway: true)
                        .modifier(PresenceAvailability(partner: nil, unreadChats: 0, showsActions: false))
                        .environment(PartnerStatusModel?.none)
                        .scaleEffect(PaeoniaSpacing.compactButtonHeight / PresenceAvatar.outerSize.height)
                        .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                        .paeoniaGlassEffect(.regular, in: Circle())
                        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 12, y: 4)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(
                            reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.callOverlay)))
                }
            }
            .partnerOverlayRegion(.toolbarAvatar)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct PresenceToolbarItem: ToolbarContent {
    @Environment(\.callBubbleSource) private var overlay

    var body: some ToolbarContent {
        if let edge = overlay?.toolbarAvatarEdge {
            ToolbarItem(placement: edge == .leading ? .topBarLeading : .topBarTrailing) {
                PresenceToolbarSlot()
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }
}

extension CallOverlayModel {
    /// Where the front tab's bar has the avatar now, in the window.
    var toolbarAvatarSlot: CGRect? {
        guard let edge = toolbarAvatarEdge else { return nil }
        return surroundings.toolbarPlace ?? surroundings.pushedBar?.slot(at: edge)
    }

    var toolbarAvatarEdge: HorizontalEdge? {
        // Measure the slot while the launch screen is still up. Waiting for the
        // overlay window to show would move the other buttons after the reveal.
        guard spot.height == .top else { return nil }
        if shownLayer != .presence {
            guard shownLayer == .hidden, callLayer == nil, presence.reservesAvatarSpace else { return nil }
        }
        // Under a cover the slot stays, so the buttons beside it don't move and the avatar can go back in.
        guard !presence.isPutAway else { return nil }
        // Leave a face dropped further along the top where the person put it.
        if let x = spot.x {
            let distance = spot.isLeading ? x : avatarLayerFrame.width - x
            guard distance <= CallBubblePlacement.margin + PresenceAvatar.outerSize.width else { return nil }
        }
        return spot.edge
    }
}
