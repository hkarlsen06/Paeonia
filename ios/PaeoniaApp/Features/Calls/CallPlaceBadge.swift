import SwiftUI

/// The partner's place badge on the full call screen, which covers their avatar and the call's
/// bubble: on the face in a voice call and beside the name in a video call. A tap shrinks the call
/// to its bubble and opens the game, the drawing or the chat the partner is in. While this person
/// is there too it is only a picture. VoiceOver reads where the partner is, such as "Playing Mind Meld".
struct CallPlaceBadge: View {
    let place: PresencePlace
    /// Nil while this person is where the partner is.
    let open: (() -> Void)?
    var scale: CGFloat = 1

    var body: some View {
        if let open {
            Button(action: open) { badge }
                .buttonStyle(.plain)
                // At least 44 points across, the smallest tap target Apple's guidelines allow.
                .contentShape(Circle().inset(by: -max(0, 22 - 10 * scale)))
        } else {
            badge
        }
    }

    private var badge: some View {
        PresencePlaceBadge(place: place, scale: scale)
            .accessibilityElement()
            .accessibilityLabel(Text(place.title))
    }
}
