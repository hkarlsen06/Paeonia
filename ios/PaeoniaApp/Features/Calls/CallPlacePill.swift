import SwiftUI

/// The pill that says where the partner is, on the call: under the bubble, on the ready-to-call screen, and on the
/// bottom edge of a video call while its controls hide. While they show, the place is in the line with the call's
/// time (`CallTitlePlace`). A tap on a place goes there, and the call shrinks to its bubble, or opens the call screen
/// while the partner has it open.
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
