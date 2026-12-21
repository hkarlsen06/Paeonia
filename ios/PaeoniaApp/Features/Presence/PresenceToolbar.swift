import SwiftUI

/// The system toolbar and the custom Us header reserve the same space.
/// The floating window owns the face, gestures and accessibility element.
struct PresenceToolbarSlot: View {
    var body: some View {
        Color.clear
            .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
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
    var toolbarAvatarEdge: HorizontalEdge? {
        // Measure the slot while the launch screen is still up. Waiting for the
        // overlay window to show would move the other buttons after the reveal.
        guard spot.height == .top else { return nil }
        if shownLayer != .presence {
            guard shownLayer == .hidden, callLayer == nil, presence.reservesAvatarSpace else { return nil }
        }
        if case .tucked = presence.mode { return nil }
        // Leave a face dropped further along the top where the person put it.
        if let x = spot.x {
            let distance = spot.isLeading ? x : avatarLayerFrame.width - x
            guard distance <= CallBubblePlacement.margin + PresenceAvatar.outerSize.width else { return nil }
        }
        return spot.edge
    }
}
