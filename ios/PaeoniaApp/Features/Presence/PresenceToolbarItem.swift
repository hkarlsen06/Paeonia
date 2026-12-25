import SwiftUI

/// Keeps a place for the partner's avatar among a screen's toolbar buttons.
package struct PresenceToolbarItem: ToolbarContent {

    package init() {
    }

    @Environment(\.partnerOverlayHost) private var overlay

    package var body: some ToolbarContent {
        if let overlay, let edge = overlay.toolbarAvatarEdge {
            ToolbarItem(placement: edge == .leading ? .topBarLeading : .topBarTrailing) {
                overlay.toolbarAvatarPlace
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }
}
