import SwiftUI

/// Where Home's map puts the two avatars, how big and how visible they are, and the map's
/// own fade-in, all read from the camera the map is drawing.
extension HomeMapLayout {
    /// Over the avatars, which may sit under it while the person looks around.
    func showBothButton(_ couple: HomeMapCouple, _ screen: HomeMapScreen) -> some View {
        band(couple, screen) { metrics in
            HomeMapShowBothButton(
                explorer: explorer,
                onDetails: { isShowingMapDetails = true },
                mapBottom: metrics.framedBottom
            )
        }
    }

    func mapAvatars(
        own: AnyView, partner: AnyView, couple: HomeMapCouple?, screen: HomeMapScreen
    ) -> some View {
        band(couple, screen) { metrics in
            let points = points(couple, metrics)
            // On a short map there is no room to go around each other
            // when the two change sides. Pass the partner behind you.
            let behind = explorer.start != nil ? 1 : min(1, max(0, points.separation / avatarSize - 0.35))
            own.scaleEffect(avatarScale).opacity(metrics.avatarOpacity(at: points.own))
                .position(points.own)
                .zIndex(1)
            partner.scaleEffect(avatarScale).opacity(metrics.avatarOpacity(at: points.partner) * behind)
                .environment(\.partnerStatusEdge, points.partnerOuterEdge)
                .environment(\.storyMarkerLabelOpacity, labelOpacity(points, metrics))
                .position(points.partner)
        }
    }

    /// Tall labels can cross even when the portraits have room to pass.
    /// Fade the ones behind the other marker as their edges meet.
    private func labelOpacity(_ points: HomeMapAvatarPoints, _ metrics: HomeMapMetrics) -> Double {
        guard explorer.start == nil else { return 1 }
        let width = min(metrics.avatarBounds.width, 2 * metrics.markers.halfWidth + PaeoniaSpacing.space8)
        let height = metrics.markers.above + metrics.markers.below + PaeoniaSpacing.space8
        let overlap = min(
            width - abs(points.own.x - points.partner.x),
            height - abs(points.own.y - points.partner.y)
        )
        return min(1, max(0, 1 - overlap / (avatarSize / 2)))
    }

    /// Follow the camera's current projection instead of animating to its destination.
    /// Without the intro, before the map's first frame, use the same math that places the map.
    /// While tiles are offline the intro still runs. Showing the destination
    /// before its first frame would send both portraits back to the start.
    func points(_ couple: HomeMapCouple?, _ metrics: HomeMapMetrics) -> HomeMapAvatarPoints {
        guard let couple else { return waitingPoints(metrics) }
        if reduceMotion && explorer.start == nil { return landingPoints(couple, metrics) }
        if drawsAppleMap {
            if let markers = appleMotion.frame?.markers { return markers.points.clamped(to: metrics.avatarBounds) }
            return previewedMap ? waitingPoints(metrics) : landingPoints(couple, metrics)
        }
        guard let mapProjection, mapProjection.introProgress > 0 else { return waitingPoints(metrics) }
        let raw = HomeMapAvatarPoints(own: mapProjection.own, partner: mapProjection.partner)
        guard mapProjection.introProgress < 1 else {
            // While the person looks around, the avatars stay on the map, off its edges too.
            // They start from where they sat on the couple's framing, so they don't jump.
            guard let start = explorer.start else {
                return mapProjection.markers?.points.clamped(to: metrics.avatarBounds) ?? landingPoints(couple, metrics)
            }
            let framing = framing(couple, metrics)
            return raw.pinned(
                zoomChange: pow(2, mapProjection.zoom - start.zoom),
                turn: (start.direction - mapProjection.direction) * .pi / 180,
                around: HomeMapLibreView.midpoint(framing.own, framing.partner)
            ) { fitted(separated($0, isNear: couple.isNear, in: metrics), in: metrics) }
        }
        return introPoints(raw, couple, metrics, mapProjection)
    }

    func introPoints(
        _ raw: HomeMapAvatarPoints,
        _ couple: HomeMapCouple,
        _ metrics: HomeMapMetrics,
        _ projection: HomeMapProjection
    ) -> HomeMapAvatarPoints {
        // The map carries the avatars to where they land, so only a start the camera could
        // not reach is left to make up.
        let end = landingPoints(couple, metrics)
        let points = raw.duringIntro(
            rawStart: projection.introStart,
            waiting: waitingPoints(metrics),
            rawEnd: end,
            end: end,
            progress: projection.introProgress
        )
        // The endpoints already allow for both markers. Reapplying a left/right
        // spacing rule mid-turn flips them the instant one passes the other.
        return points.kept(inside: metrics.avatarBounds)
    }

    /// Where the map's intro takes the avatars from and to, in the map view's points.
    /// Reduce Motion has no intro. When replacing Apple Maps the portraits
    /// have already landed, so only subsequent moves need their positions.
    func introSpots(_ couple: HomeMapCouple, _ metrics: HomeMapMetrics) -> HomeMapLibreView.IntroSpots? {
        guard !reduceMotion else { return nil }
        return HomeMapLibreView.IntroSpots(
            waiting: drawsAppleMap ? nil : waitingPoints(metrics).offsetBy(metrics.screen.mapBleed),
            landing: landingPoints(couple, metrics).offsetBy(metrics.screen.mapBleed)
        )
    }

    /// Where the avatars sit once the map has framed the couple.
    func landingPoints(_ couple: HomeMapCouple, _ metrics: HomeMapMetrics) -> HomeMapAvatarPoints {
        let framing = framing(couple, metrics)
        let places = HomeMapAvatarPoints(own: framing.own, partner: framing.partner)
        return fitted(separated(places, isNear: couple.isNear, in: metrics), in: metrics)
    }

    /// Smaller as the person zooms out from where they started looking around, so far
    /// out the avatars are too small to see. Never bigger than their usual size.
    var avatarScale: CGFloat {
        guard let start = explorer.start, let mapProjection else { return 1 }
        return min(1, pow(2, mapProjection.zoom - start.zoom))
    }

    /// Side by side in the middle of the open map, where the avatars wait while it loads.
    /// After the world preview, start where they sat in the row.
    func waitingPoints(_ metrics: HomeMapMetrics) -> HomeMapAvatarPoints {
        if previewedMap {
            return rowPoints(metrics)
        }
        let near = HomeMapMetrics(
            screen: metrics.screen, bandHeight: metrics.bandHeight, avatarSize: avatarSize, isNear: true,
            markerMeasurements: metrics.markers
        )
        let center = CGPoint(x: near.framedBox.midX, y: near.framedBox.midY)
        let together = separated(HomeMapAvatarPoints(own: center, partner: center), isNear: true, in: near)
        return fitted(together, in: near)
    }

    /// The middles of the portraits in the row of avatars without a map, in the page's
    /// coordinates, worked out the way `HomeStoriesStrip` lays out the row.
    private func rowPoints(_ metrics: HomeMapMetrics) -> HomeMapAvatarPoints {
        let screen = metrics.screen
        let half = metrics.markers.halfWidth + HomeStoriesStrip.heartGap / 2
        let y = rowTop(screen) + metrics.markers.above
        let middle = ((screen.cardsColumnEnd ?? 0) + screen.width) / 2
        return HomeMapAvatarPoints(
            own: CGPoint(x: middle - half, y: y),
            partner: CGPoint(x: middle + half, y: y)
        )
    }

    /// Clamping to the map can bring markers together. Keep their complete content apart.
    func fitted(_ points: HomeMapAvatarPoints, in metrics: HomeMapMetrics) -> HomeMapAvatarPoints {
        let kept = points.kept(inside: metrics.avatarBounds)
        let horizontal = 2 * metrics.markers.halfWidth + PaeoniaSpacing.space8
        let vertical = metrics.markers.above + metrics.markers.below + PaeoniaSpacing.space8
        // Ease out the horizontal clearance as soon as they fit vertically.
        // Dropping all of it on that frame makes the portraits snap sideways.
        let distance = abs(kept.own.y - kept.partner.y)
        let clearance = min(1, max(0, 1 - (distance - vertical) / PaeoniaSpacing.space40))
        let spacing = min(horizontal, metrics.avatarBounds.width)
        guard abs(kept.own.x - kept.partner.x) < spacing, clearance > 0 else { return kept }
        let half = spacing / 2
        let middle = min(
            max((kept.own.x + kept.partner.x) / 2, metrics.avatarBounds.minX + half),
            metrics.avatarBounds.maxX - half
        )
        let direction: CGFloat = points.partnerOuterEdge == .trailing ? 1 : -1
        return HomeMapAvatarPoints(
            own: CGPoint(x: kept.own.x + (middle - direction * half - kept.own.x) * clearance, y: kept.own.y),
            partner: CGPoint(
                x: kept.partner.x + (middle + direction * half - kept.partner.x) * clearance, y: kept.partner.y
            )
        )
    }

    /// Faint while it previews the world, once it has loaded, so it fades in instead of
    /// appearing. The map fades in over the first half of the intro, from the preview's
    /// faintness when it showed the world.
    func mapOpacity(_ couple: HomeMapCouple?) -> Double {
        guard !drawsAppleMap else { return 1 }
        guard couple != nil else { return mapTiles.tiles == .available ? Self.previewOpacity : 0 }
        guard !reduceMotion else { return 1 }
        let start = mapProjection?.introFromPreview ?? previewedMap ? Self.previewOpacity : 0
        guard let mapProjection else { return start }
        return start + (1 - start) * min(1, mapProjection.introProgress * 2)
    }

    static var previewOpacity: Double { 0.5 }

    /// Apart, the heart that sat between the avatars in the row stays between them as the
    /// map flies in from the world preview, and fades out over the start of the flight.
    var rowHeartFade: Double {
        guard !drawsAppleMap, !reduceMotion, mapProjection?.introFromPreview ?? previewedMap else { return 0 }
        return max(0, 1 - (mapProjection?.introProgress ?? 0) * 3)
    }

    private func separated(
        _ points: HomeMapAvatarPoints, isNear: Bool, in metrics: HomeMapMetrics
    ) -> HomeMapAvatarPoints {
        // Wide enough that the two note bubbles never touch.
        let decorations = avatarStyling?.decorations ?? CoupleAvatarDecorations()
        let decoratedWidth = avatarSize * (1 + decorations.own.outset + decorations.partner.outset)
        let minimum = max(
            StoryNoteBubble.maxWidth + PaeoniaSpacing.space8,
            decoratedWidth + PaeoniaSpacing.space16,
            2 * metrics.markers.halfWidth + PaeoniaSpacing.space8
        )
        guard isNear else {
            // Apart: pushed away from each other along the line between the two places,
            // so north stays north, with room for a note bubble when one sits above the other.
            let apart = max(minimum, avatarSize + 56)
            let (own, partner) = CoupleMapFraming.separated(points.own, points.partner, minimumDistance: apart)
            return HomeMapAvatarPoints(own: own, partner: partner)
        }
        // Together: side by side around the midpoint, you on the left, with room for the heart between.
        let together = max(minimum, avatarSize + HomeStoriesStrip.heartGap)
        let mid = CGPoint(x: (points.own.x + points.partner.x) / 2, y: (points.own.y + points.partner.y) / 2)
        return HomeMapAvatarPoints(
            own: CGPoint(x: mid.x - together / 2, y: mid.y),
            partner: CGPoint(x: mid.x + together / 2, y: mid.y)
        )
    }
}
