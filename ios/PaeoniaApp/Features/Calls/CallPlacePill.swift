import SwiftUI

/// The pill that says where the partner is, on the call: under the bubble, under the face in a voice
/// call, above the controls in a video call, and in the partner's picture while either phone sends both
/// cameras. A tap on a place goes there, and the call shrinks to its
/// bubble, or opens the call screen while the partner has it open.
struct CallPlacePill: View {
    let content: PresencePlacePill.Content
    let open: (AppPlace) -> Void
    var scale: CGFloat = 1
    var wraps = false

    var body: some View {
        PresencePlacePill(content: content, open: action, scale: scale, wraps: wraps)
    }

    private var action: (() -> Void)? {
        guard case let .place(place, _) = content else { return nil }
        return { open(place) }
    }
}

extension CallPlacePill {
    init(content: PresencePlacePill.Content, model: CallOverlayModel, scale: CGFloat = 1) {
        self.init(content: content, open: model.openPartnerPlace, scale: scale)
    }
}
