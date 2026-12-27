import SwiftUI

/// Without a map, the faces and today's question grow with the room the page has to spare.
extension HomeMapLayout {
    /// How tall each part of the page is, without the gaps between them.
    struct PartHeights: Equatable {
        var portraits: CGFloat = 0
        var notice: CGFloat = 0
        var cards: CGFloat = 0
        var tiles: CGFloat = 0
    }

    /// The row as it was drawn last, where the map picks the portraits up.
    struct PortraitRow {
        var markers = StoryMarkerMeasurements()
        var scale: CGFloat = 1
    }

    /// What growing all the way adds to their size.
    private static var portraitGrowth: CGFloat { 0.2 }
    private static var questionGrowth: CGFloat { 0.2 }
    /// The gaps keep this much together beyond their smallest.
    private static var roomForGaps: CGFloat { PaeoniaSpacing.space32 }
    /// About how much taller the page gets when they grow all the way. `updateGrowth` corrects itself
    /// by the room that is left, so it doesn't have to be exact.
    private static var heightOfGrowth: CGFloat { 36 }
    /// A smaller change isn't worth moving the page for, and could go back and forth.
    private static var smallestStep: CGFloat { 0.1 }
    /// How far the partner's battery and temperature reach past their portrait.
    private static var statusBubbleWidth: CGFloat { 42 }

    /// How big the faces and the heart are. What is written around them keeps its size.
    func portraitScale(_ screen: HomeMapScreen) -> CGFloat {
        guard growth > 0, !reservesMapSpace else { return 1 }
        // The bubbles hang on the outer side of the portrait, at an angle.
        let portrait = (avatarSize / 2 + StoryRingAvatar.ringGap) * 0.5.squareRoot()
        let reach = max(markerMeasurements.heartReach.own, markerMeasurements.heartReach.partner) + portrait
        let room = screen.width / 2 - PaeoniaSpacing.space12 - Self.statusBubbleWidth
        // In steps, because the size also changes what is measured here.
        let fits = (room / reach * 20).rounded(.down) / 20
        return max(1, min(1 + Self.portraitGrowth * growth, fits))
    }

    func questionRoom(_ screen: HomeMapScreen) -> DailyPromptRoom {
        DailyPromptRoom(
            scale: reservesMapSpace ? 1 : 1 + Self.questionGrowth * growth,
            width: screen.width - 2 * (screen.sideMargin + HomeCardInset.width(dynamicTypeSize))
        )
    }

    /// The room the page has now, beyond its smallest gaps. Nil where nothing grows: on a map, beside a
    /// column of cards, and with large text, which needs the room itself.
    func roomToSpare(_ screen: HomeMapScreen) -> CGFloat? {
        guard !reservesMapSpace, cardsColumnWidth == nil, dynamicTypeSize <= .xxLarge, partHeights.portraits > 0
        else { return nil }
        let parts = partHeights.portraits + partHeights.notice + partHeights.cards + partHeights.tiles
        return screen.fillHeight - rowTop(screen) - HomeMapPageLayout.smallestGaps - parts
    }

    /// The map keeps the last size, for when it goes away again.
    func updateGrowth(_ room: CGFloat?) {
        guard !reservesMapSpace else { return }
        guard let room else { return growth = 0 }
        let fitting = min(1, max(0, growth + (room - Self.roomForGaps) / Self.heightOfGrowth))
        guard fitting == 0 || fitting == 1 || abs(fitting - growth) >= Self.smallestStep else { return }
        growth = fitting
    }
}
