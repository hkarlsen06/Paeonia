import SwiftUI

/// Where the note bubble, the status bubbles and the pills sit around each portrait.
extension HomeStoriesStrip {
    static let heartWidth: CGFloat = 44
    private static let heartOverlap: CGFloat = 4
    static let heartGap = heartWidth - 2 * heartOverlap

    /// Reserve the same gap with or without the heart on the map row.
    /// The separate stories row leaves enough room for both note bubbles.
    var avatarSpacing: CGFloat {
        if middle != nil { return -Self.heartOverlap * scale }
        if matchesMapRow { return Self.heartGap * scale }
        return StoryNoteBubble.maxWidth - avatarSize + PaeoniaSpacing.space8
    }

    /// When the partner left the app, while they are out of it and both of the two show it.
    var partnerLastInAppAt: Date? {
        guard let reading = partnerStatusModel?.reading, !reading.partnerInApp else { return nil }
        return reading.partnerLastInAppAt
    }

    /// When the partner was last in the app under the portrait, and their battery and weather on its edge.
    func partnerStatus(_ decoration: AvatarDecoration, hasStory: Bool) -> some View {
        let name = people.partnerName
        return ZStack(alignment: .top) {
            ZStack(alignment: .top) {
                if let partnerLastInAppAt {
                    statusSlot(decoration: decoration) {
                        PartnerLastInApp(lastInAppAt: partnerLastInAppAt) { partnerLastInAppHeight = $0 }
                            .modifier(StoryMarkerLabel())
                    }
                    .transition(.opacity)
                } else {
                    // The line's room is there without it, so nothing under it moves as it comes and goes.
                    statusSlot(decoration: decoration) {
                        PartnerLastInApp(lastInAppAt: .now.addingTimeInterval(-3_600)) { partnerLastInAppHeight = $0 }
                    }
                    .hidden()
                    .transition(.identity)
                }
            }
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: partnerLastInAppAt == nil)
            PartnerStatusBadge(
                partnerName: name, diameter: portraitDiameter, locationCapturedAt: partnerLocationCapturedAt,
                opensFromPortrait: !hasStory
            )
        }
    }

    /// The partner's first pill. Without a story the line under the portrait takes the pill's place,
    /// and at large text it can be taller, so the name under it moves down.
    func pillMinHeight(_ ring: StoryRingState) -> CGFloat {
        max(PaeoniaSpacing.compactButtonHeight, ring == .noStory ? partnerLastInAppHeight : 0)
    }

    /// The last pill's button reaches this far below what shows of the pill, whose text and padding
    /// are the line's. At large text the pill fills its button. The names go below it when they show.
    var roomBelowPills: CGFloat {
        guard partnerLastInAppHeight > 0, !showsControls else { return 0 }
        return max(0, PaeoniaSpacing.compactButtonHeight - partnerLastInAppHeight)
    }

    /// Room above a pill: a row below the status bubbles while they show, with the same gap between
    /// the two rows as between the portrait and the first.
    func pillClearance(_ decoration: AvatarDecoration, below statusHeight: CGFloat) -> CGFloat {
        guard statusHeight > 0 else { return pillClearance(decoration) }
        return pillClearance(decoration) + statusHeight + avatarGap
    }

    /// The portrait's frame, with the gap the ring keeps around the photo.
    var portraitDiameter: CGFloat { avatarSize + 2 * StoryRingAvatar.ringGap }

    /// The gap between a portrait, its decoration included, and the note bubble above it or the pills
    /// below it, and between two rows of pills.
    var avatarGap: CGFloat { PaeoniaSpacing.space8 * scale }

    /// How far what shows of the portrait reaches past its frame. A plain portrait shows its dark
    /// backing and ring out to the frame. A decorated one has neither, so it shows the photo, which sits
    /// `ringGap` inside the frame, and the artwork, which can reach past it.
    func reach(_ decoration: AvatarDecoration, outset: CGFloat) -> CGFloat {
        decoration == .none ? 0 : avatarSize * outset - StoryRingAvatar.ringGap
    }

    /// From the bottom of the portrait's frame to the top of its first pill.
    func pillClearance(_ decoration: AvatarDecoration) -> CGFloat {
        let gap = reach(decoration, outset: decoration.bottomOutset) + avatarGap
        // The temperature can extend below the portrait at accessibility sizes.
        return dynamicTypeSize.isAccessibilitySize ? max(gap, PaeoniaSpacing.space20) : gap
    }

    /// From the top of the portrait's frame to the bottom of its note bubble's body.
    func noteClearance(_ decoration: AvatarDecoration) -> CGFloat {
        reach(decoration, outset: decoration.topOutset) + avatarGap
    }

    func noteSpace(_ text: String?, decoration: AvatarDecoration) -> some View {
        StoryNoteBubble(text: text, width: markerWidth(decoration)).bodySpace
            .padding(.bottom, noteClearance(decoration))
    }

    /// When the partner was last in the app, or your own Busy, in the slot under the portrait, where the
    /// first pill goes, and centred so it stays on screen when the portrait sits near the edge. The
    /// pill moves one row down (`pillClearance(_:below:)`). It sits over the avatar's button, not in
    /// it, so a tap on Busy opens its menu and not the stories.
    func statusSlot(decoration: AvatarDecoration, @ViewBuilder badge: () -> some View) -> some View {
        let gap = pillClearance(decoration)
        return Color.clear
            .frame(width: markerWidth(decoration), height: portraitDiameter)
            .overlay(alignment: .bottom) {
                badge()
                    .alignmentGuide(VerticalAlignment.bottom) { $0[.top] - gap }
            }
    }
}

extension EnvironmentValues {
    /// How much bigger than usual the bubbles and the pills around the portraits on Us are.
    @Entry var storyScale: CGFloat = 1
    @Entry var storyMarkerLabelOpacity: Double = 1
}

/// Keep the marker's measurements and its portrait while its labels pass behind another marker.
struct StoryMarkerLabel: ViewModifier {
    @Environment(\.storyMarkerLabelOpacity) private var opacity

    func body(content: Content) -> some View {
        content.opacity(opacity)
    }
}

nonisolated extension VerticalAlignment {
    private enum StoryAvatarMiddle: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }

    /// The middle of the avatars in the stories row, below the room kept for note bubbles.
    static let storyAvatarMiddle = VerticalAlignment(StoryAvatarMiddle.self)

    private enum StoryPillsBottom: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context.height }
    }

    /// Where the stories row ends to the eye, at the bottom of its last pill.
    static let storyPillsBottom = VerticalAlignment(StoryPillsBottom.self)
}
