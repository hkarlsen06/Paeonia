import SwiftUI

/// The pill that says where the partner is, on the call: under the bubble, under the face in a voice
/// call, and above the controls in a video call. A tap on a place goes there, and the call shrinks to its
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

/// Where the pill and the notices over it sit in a video call, from the top of the stack under the face.
nonisolated struct CallPlacePillPlacement: Equatable {
    /// Nil while no pill shows over the video.
    let pillHeight: CGFloat?
    /// False while the controls hide and the pill moves down into their room.
    let controlsShow: Bool
    let bottomHeight: CGFloat
    /// The call's row of buttons, the bottom of `bottomHeight`.
    let controlsRowHeight: CGFloat
    /// The row over the call's buttons holds only the flip button, at its end.
    let besideFlip: Bool

    /// Above the controls, or level with a lone flip button. While they hide, at the bottom of the safe
    /// area, where its tap margin leaves the capsule a small margin.
    var pillBottom: CGFloat {
        guard controlsShow else { return bottomHeight + CallScreen.bottomPadding }
        return (besideFlip ? bottomHeight - controlsRowHeight : 0) - PaeoniaSpacing.space16
    }

    /// Above the controls, and above the pill when it sits there.
    var noticesBottom: CGFloat {
        let bottom = controlsShow ? -PaeoniaSpacing.space16 : bottomHeight
        guard let pillHeight else { return bottom }
        return min(bottom, pillBottom - pillHeight - PaeoniaSpacing.space8)
    }
}
