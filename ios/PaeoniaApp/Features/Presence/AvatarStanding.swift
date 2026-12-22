import SwiftUI

/// Where the avatar stands while something is over the app's screens. It moves only when that would
/// be under it: a menu beside it, an alert in the middle or half a sheet leaves it where it is, and a
/// sheet with an empty corner in its top row takes it there.
struct AvatarStanding: Equatable {
    var ground = PartnerOverlayLayout.Ground.underCovers
    /// The avatar would hide something, so it tucks away at this edge.
    var tuckEdge: HorizontalEdge?
}

extension CallOverlayModel {
    func avatarStanding(in proxy: GeometryProxy) -> AvatarStanding {
        let under = avatarPosition(in: placement(in: proxy, over: .underCovers))
        // Tucked away already, the avatar has nowhere to go. Only the tab may have to move.
        guard !presence.isPutAway, !under.needsTab else { return AvatarStanding() }
        var standing = AvatarStanding()
        var position = under
        if let cover = surroundings.cover {
            let sheet = cover.frame.offsetBy(
                dx: -proxy.frame(in: .global).minX, dy: -proxy.frame(in: .global).minY)
            if sheet.intersects(under.frame(of: PresenceAvatar.outerSize)) {
                let front = placement(in: proxy, over: .underPopup)
                let isPlaced = front.layout.visit.flatMap { bubble.adjustments[$0]?.spot } != nil
                if isPlaced {
                    // The person put the avatar or its tab there, over this cover.
                    standing.ground = .underPopup
                    standing.tuckEdge = presence.isTuckedByCover ? spot.edge : nil
                } else if let edge = toolbarAvatarEdge, front.fittingToolbarAvatar(at: edge).toolbarAvatar != nil {
                    standing.ground = .underPopup
                } else {
                    standing.tuckEdge = spot.edge
                }
                position = avatarPosition(in: front)
            }
        }
        if let popup = surroundings.popup {
            let frame = popup.offsetBy(dx: -proxy.frame(in: .global).minX, dy: -proxy.frame(in: .global).minY)
            if frame.intersects(position.frame(of: PresenceAvatar.outerSize)) { standing.tuckEdge = spot.edge }
        }
        // Brought out by the person, it keeps clear of what is there.
        if standing.tuckEdge != nil, presence.isOutOverCover { standing.ground = .front }
        return standing
    }

    private func avatarPosition(in placement: CallBubblePlacement) -> PartnerPosition {
        let fitted = toolbarAvatarEdge.map { placement.fittingToolbarAvatar(at: $0) } ?? placement
        return fitted.position(.avatar, float: bubble, base: PresenceAvatar.outerSize)
    }
}
