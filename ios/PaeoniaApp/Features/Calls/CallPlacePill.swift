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

/// Where the pill and the notices over it sit in a video call, from the top of the stack under the face.
nonisolated struct CallPlacePillPlacement: Equatable {
    /// Nil while no pill shows over the video.
    let pillHeight: CGFloat?
    /// False while the controls hide and the previews and the pill move down into their room.
    let makesRoomForControls: Bool
    let bottomHeight: CGFloat
    /// The call's row of buttons, the bottom of `bottomHeight`.
    let controlsRowHeight: CGFloat
    /// The row over the call's buttons holds only the flip button, at its end.
    let besideFlip: Bool

    /// Level with a lone flip button. Otherwise the capsule's bottom sits where the previews' room ends,
    /// so it lines up with a preview in a bottom corner, and its tap margin hangs below.
    var pillBottom: CGFloat {
        if makesRoomForControls, besideFlip { return bottomHeight - controlsRowHeight - PaeoniaSpacing.space16 }
        let room = CallStageLayout.margins(
            safeArea: EdgeInsets(), controlsHeight: makesRoomForControls ? bottomHeight : nil)
        return bottomHeight + CallScreen.bottomPadding - room.bottom + PresencePlacePill.tapMargin
    }

    /// Above the controls, and above the pill when it sits there.
    var noticesBottom: CGFloat {
        let bottom = makesRoomForControls ? -PaeoniaSpacing.space16 : bottomHeight
        guard let pillHeight else { return bottom }
        return min(bottom, pillBottom - pillHeight - PaeoniaSpacing.space8)
    }
}
