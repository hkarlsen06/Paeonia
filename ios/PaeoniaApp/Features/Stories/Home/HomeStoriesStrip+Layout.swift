import SwiftUI

/// Where the note bubble, the status bubbles and the pills sit around each portrait.
extension HomeStoriesStrip {
    /// Room above a pill: a row below the status bubbles while they show, with the same gap between
    /// the two rows as between the portrait and the first.
    func pillClearance(_ decoration: AvatarDecoration, below statusHeight: CGFloat) -> CGFloat {
        guard statusHeight > 0 else { return pillClearance(decoration) }
        return pillClearance(decoration) + statusHeight + Self.avatarGap
    }

    /// The portrait's frame, with the gap the ring keeps around the photo.
    var portraitDiameter: CGFloat { avatarSize + 2 * StoryRingAvatar.ringGap }

    /// The gap between a portrait, its decoration included, and the note bubble above it or the pills
    /// below it, and between two rows of pills.
    static let avatarGap = PaeoniaSpacing.space8

    /// How far what shows of the portrait reaches past its frame. A plain portrait shows its dark
    /// backing and ring out to the frame. A decorated one has neither, so it shows the photo, which sits
    /// `ringGap` inside the frame, and the artwork, which can reach past it.
    func reach(_ decoration: AvatarDecoration, outset: CGFloat) -> CGFloat {
        decoration == .none ? 0 : avatarSize * outset - StoryRingAvatar.ringGap
    }

    /// From the bottom of the portrait's frame to the top of its first pill.
    func pillClearance(_ decoration: AvatarDecoration) -> CGFloat {
        reach(decoration, outset: decoration.bottomOutset) + Self.avatarGap
    }

    /// From the top of the portrait's frame to the bottom of its note bubble's body.
    func noteClearance(_ decoration: AvatarDecoration) -> CGFloat {
        reach(decoration, outset: decoration.topOutset) + Self.avatarGap
    }

    func noteSpace(_ text: String?, decoration: AvatarDecoration) -> some View {
        StoryNoteBubble.bodySpace(text: text)
            .padding(.bottom, noteClearance(decoration))
    }

    /// How old the partner's place is, or your own Busy, in the slot under the portrait, where the
    /// first pill goes, and centred so it stays on screen when the portrait sits near the edge. The
    /// pill moves one row down (`pillClearance(_:below:)`). It sits over the avatar's button, not in
    /// it, so a tap on Busy opens its menu and not the stories.
    func statusSlot(
        height: CGFloat, decoration: AvatarDecoration, @ViewBuilder badge: () -> some View
    ) -> some View {
        let diameter = portraitDiameter
        let drop = height / 2 + pillClearance(decoration)
        return Color.clear
            .frame(width: diameter, height: diameter)
            .overlay(alignment: .bottom) {
                badge()
                    .alignmentGuide(VerticalAlignment.bottom) { badge in
                        badge[VerticalAlignment.center] - drop
                    }
            }
    }
}

extension VerticalAlignment {
    private enum StoryAvatarMiddle: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }

    /// The middle of the avatars in the stories row, below the room kept for note bubbles.
    static let storyAvatarMiddle = VerticalAlignment(StoryAvatarMiddle.self)
}
