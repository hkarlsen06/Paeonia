import SwiftUI

/// The pill that says where the partner is, on the call: under the bubble, under the face in a voice
/// call, and above the controls in a video call. A tap on a place goes there, and the call shrinks to its
/// bubble, or opens the call screen while the partner has it open.
struct CallPlacePill: View {
    let content: PresencePlacePill.Content
    let open: (AppPlace) -> Void
    var scale: CGFloat = 1

    var body: some View {
        PresencePlacePill(content: content, open: action, scale: scale)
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

    /// Above the controls, or level with a lone flip button, or in the controls' room while they hide.
    var pillBottom: CGFloat {
        guard controlsShow else { return bottomHeight }
        return (besideFlip ? bottomHeight - controlsRowHeight : 0) - PaeoniaSpacing.space16
    }

    var noticesBottom: CGFloat {
        let bottom = controlsShow ? -PaeoniaSpacing.space16 : bottomHeight
        return min(bottom, clearance ?? bottom)
    }

    /// How far above the controls' room the pill reaches, which a fitted shared screen keeps clear of.
    var rise: CGFloat {
        max(0, -PaeoniaSpacing.space16 - (clearance ?? 0))
    }

    /// The line over the pill that the notices and a fitted shared screen keep above.
    private var clearance: CGFloat? {
        pillHeight.map { pillBottom - $0 - PaeoniaSpacing.space8 }
    }
}
