import SwiftUI

/// Where the note bubble, the status bubbles and the pills sit around each portrait.
extension HomeStoriesStrip {
    static let heartWidth: CGFloat = 44
    /// How much of each portrait the heart covers, so it holds the two together.
    private static let heartOverlap: CGFloat = 8
    static let heartGap = heartWidth - 2 * heartOverlap

    /// The heart covers as much of the partner's portrait as of yours, frames included. Two note
    /// bubbles just fit side by side over them. Large text needs more room than that, so there the
    /// heart only touches the portraits' own room.
    func heartReach(_ decorations: CoupleAvatarDecorations, smaller: CGFloat = 0) -> StoryHeartReach {
        let size = avatarSize - smaller
        // `smaller` is the difference to the size on the map, where the scale is 1.
        let gap = Self.heartGap * (smaller > 0 ? 1 : scale) / 2
        guard !dynamicTypeSize.isAccessibilitySize else {
            return StoryHeartReach(
                own: markerWidth(decorations.own, avatarSize: size) / 2 + gap,
                partner: markerWidth(decorations.partner, avatarSize: size) / 2 + gap
            )
        }
        return StoryHeartReach(
            own: size * (0.5 + decorations.own.sideOutsets.right) + gap,
            partner: size * (0.5 + decorations.partner.sideOutsets.left) + gap
        )
    }

    /// The two portraits with the heart over the edges of both, or the same gap without it.
    func heldTogether(
        _ own: some View, _ partner: some View, decorations: CoupleAvatarDecorations
    ) -> some View {
        let ownRoom = markerWidth(decorations.own) / 2
        let partnerRoom = markerWidth(decorations.partner) / 2
        let reach = heartReach(decorations)
        let heart = Self.heartWidth * scale
        // Keeps the heart in the middle of the page, whatever frames stand beside it.
        let lean = (partnerRoom + reach.partner) - (ownRoom + reach.own)
        return HStack(alignment: .storyAvatarMiddle, spacing: 0) {
            own
                .padding(.trailing, reach.own - ownRoom - heart / 2)
            ZStack {
                Color.clear.frame(width: heart, height: 0)
                if let middle { middle }
            }
            .zIndex(1)
            partner
                .padding(.leading, reach.partner - partnerRoom - heart / 2)
        }
        .padding(.leading, max(0, lean))
        .padding(.trailing, max(0, -lean))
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
                        PartnerLastInApp(partnerName: name, lastInAppAt: partnerLastInAppAt) {
                            partnerLastInAppHeight = $0
                        }
                        .modifier(StoryMarkerLabel())
                    }
                    .transition(.opacity)
                } else {
                    // The line's room is there without it, so nothing under it moves as it comes and goes.
                    statusSlot(decoration: decoration) {
                        PartnerLastInApp(partnerName: name, lastInAppAt: .now.addingTimeInterval(-3_600)) {
                            partnerLastInAppHeight = $0
                        }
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
        let gap = reach(decoration, outset: decoration.bottomOutset) + Self.avatarGap
        // The temperature can extend below the portrait at accessibility sizes.
        return dynamicTypeSize.isAccessibilitySize ? max(gap, PaeoniaSpacing.space20) : gap
    }

    /// From the top of the portrait's frame to the bottom of its note bubble's body.
    func noteClearance(_ decoration: AvatarDecoration) -> CGFloat {
        reach(decoration, outset: decoration.topOutset) + Self.avatarGap
    }

    /// As wide as on the map, so a note never wraps anew on its way there.
    func noteWidth(_ decoration: AvatarDecoration) -> CGFloat {
        markerWidth(decoration, avatarSize: avatarSize / scale)
    }

    func noteSpace(_ text: String?, decoration: AvatarDecoration) -> some View {
        StoryNoteBubble(text: text, width: noteWidth(decoration)).bodySpace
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
                    .modifier(StoryPillTextSize())
                    .alignmentGuide(VerticalAlignment.bottom) { $0[.top] - gap }
                    .modifier(underFace(decoration))
            }
    }

    // MARK: Bigger faces

    /// Keeps the note bubble on a face drawn bigger than it is laid out.
    func overFace(_ decoration: AvatarDecoration) -> StoryFaceEdge {
        StoryFaceEdge(edge: CGPoint(x: 0, y: -faceEdge(decoration, outset: decoration.topOutset)))
    }

    /// Keeps the pills under a face drawn bigger than it is laid out.
    func underFace(_ decoration: AvatarDecoration) -> StoryFaceEdge {
        StoryFaceEdge(edge: CGPoint(x: 0, y: faceEdge(decoration, outset: decoration.bottomOutset)))
    }

    /// From the middle of the photo to the end of what shows of it.
    private func faceEdge(_ decoration: AvatarDecoration, outset: CGFloat) -> CGFloat {
        avatarSize * (0.5 + (decoration == .none ? 0 : outset))
    }

    /// What a marker takes up when its photo is `smaller` points smaller. The bubble and the pills keep
    /// their size.
    func measurements(
        size: CGSize, noteHeight: CGFloat, decoration: AvatarDecoration, smaller: CGFloat = 0
    ) -> StoryMarkerMeasurements {
        var marker = StoryMarkerMeasurements(size: size, noteHeight: noteHeight, portraitDiameter: portraitDiameter)
        guard smaller > 0, size.height > 0 else { return marker }
        let share = smaller / avatarSize
        marker.above -= share * faceEdge(decoration, outset: decoration.topOutset)
        marker.below -= share * faceEdge(decoration, outset: decoration.bottomOutset)
        marker.halfWidth = markerWidth(decoration, avatarSize: avatarSize - smaller) / 2
        return marker
    }
}

extension EnvironmentValues {
    /// How much bigger than they are laid out the map draws the faces, on their way from the row.
    @Entry var storyFaceScale: CGFloat = 1
    @Entry var storyMarkerLabelOpacity: Double = 1
}

/// Keeps your pill and the partner's clear of each other. They stand side by side until the
/// accessibility sizes, where they wrap, and any bigger than this they don't both fit.
struct StoryPillTextSize: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        content.environment(\.dynamicTypeSize, size.isAccessibilitySize ? size : min(size, .xLarge))
    }
}

/// Draws the face at `storyFaceScale`.
struct StoryFace: ViewModifier {
    @Environment(\.storyFaceScale) private var scale

    func body(content: Content) -> some View {
        content.scaleEffect(scale)
    }
}

/// Moves what hangs on a face out with the face's edge, at its own size.
struct StoryFaceEdge: ViewModifier {
    /// From the middle of the face to where this hangs.
    let edge: CGPoint
    @Environment(\.storyFaceScale) private var scale

    func body(content: Content) -> some View {
        content.offset(x: edge.x * (scale - 1), y: edge.y * (scale - 1))
    }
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
