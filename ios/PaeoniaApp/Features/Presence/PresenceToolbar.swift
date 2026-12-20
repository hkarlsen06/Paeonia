import SwiftUI

/// SwiftUI places the other buttons and title around this space. The floating
/// window still owns the face, its gestures and its accessibility element.
struct PresenceToolbarItem: ToolbarContent {
    @Environment(\.callBubbleSource) private var overlay

    var body: some ToolbarContent {
        if let edge = overlay?.toolbarAvatarEdge {
            ToolbarItem(placement: edge == .leading ? .topBarLeading : .topBarTrailing) {
                Color.clear
                    .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                    .partnerOverlayRegion(.toolbarAvatar)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }
}

extension CallOverlayModel {
    var toolbarAvatarEdge: HorizontalEdge? {
        guard shownLayer == .presence, spot.height == .top else { return nil }
        if case .tucked = presence.mode { return nil }
        // Leave a face dropped further along the top where the person put it.
        if let x = spot.x {
            let distance = spot.isLeading ? x : avatarLayerFrame.width - x
            guard distance <= CallBubblePlacement.margin + PresenceAvatar.outerSize.width else { return nil }
        }
        return spot.edge
    }
}
