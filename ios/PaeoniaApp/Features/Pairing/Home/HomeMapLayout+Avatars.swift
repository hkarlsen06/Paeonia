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
            let endpoints = HomeMapEndpointCache(
                waiting: waitingPoints(metrics),
                landing: couple.map { landingPoints($0, metrics) }
            )
            HomeMapAvatarsOverlay(
                own: own,
                partner: partner,
                hasCouple: couple != nil,
                metrics: metrics,
                endpoints: endpoints,
                avatarSize: avatarSize,
                drawsAppleMap: drawsAppleMap,
                reduceMotion: reduceMotion,
                previewedMap: previewedMap,
                camera: camera,
                appleMotion: appleMotion,
                explorer: explorer
            )
        }
    }

    /// Work from the same projection as the camera. Keep its positions in
    /// map points so Show Both can start there, even after a location update.
    func pinnedMarkers(
        _ points: HomeMapAvatarPoints, zoom: Double, direction: Double,
        couple: HomeMapCouple?, metrics: HomeMapMetrics
    ) -> HomeMapMarkers? {
        guard let start = explorer.start, let couple else { return nil }
        let framing = framing(couple, metrics)
        let scale = pow(2, zoom - start.zoom)
        let pinned = points.offsetBy(metrics.screen.pageOffset).pinned(
            zoomChange: scale,
            turn: (start.direction - direction) * .pi / 180,
            around: HomeMapLibreView.midpoint(framing.own, framing.partner)
        ) {
            fitted(separated($0, isNear: couple.isNear, in: metrics), in: metrics, edge: couple.locations.partnerEdge)
        }
        return HomeMapMarkers(
            points: pinned.offsetBy(metrics.screen.mapBleed), heart: couple.isNear ? 1 : 0, scale: min(1, scale)
        )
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
        let spaced = separated(places, isNear: couple.isNear, in: metrics)
        return fitted(spaced, in: metrics, edge: couple.locations.partnerEdge)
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
        return fitted(together, in: near, edge: .trailing)
    }

    /// The middles of the portraits in the row of avatars without a map, in the page's
    /// coordinates, worked out the way `HomeStoriesStrip` lays out the row.
    private func rowPoints(_ metrics: HomeMapMetrics) -> HomeMapAvatarPoints {
        let screen = metrics.screen
        let half = metrics.markers.halfWidth + HomeStoriesStrip.heartGap / 2
        let y = rowTop(screen) + (cardsColumnWidth == nil ? rowDrop : 0) + metrics.markers.above
        let middle = ((screen.cardsColumnEnd ?? 0) + screen.width) / 2
        return HomeMapAvatarPoints(
            own: CGPoint(x: middle - half, y: y),
            partner: CGPoint(x: middle + half, y: y)
        )
    }

    /// Clamping to the map can bring markers together. Keep their complete content apart.
    private func fitted(
        _ points: HomeMapAvatarPoints, in metrics: HomeMapMetrics, edge: HorizontalEdge
    ) -> HomeMapAvatarPoints {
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
        let direction: CGFloat = edge == .trailing ? 1 : -1
        return HomeMapAvatarPoints(
            own: CGPoint(x: kept.own.x + (middle - direction * half - kept.own.x) * clearance, y: kept.own.y),
            partner: CGPoint(
                x: kept.partner.x + (middle + direction * half - kept.partner.x) * clearance, y: kept.partner.y
            )
        )
    }

    static var previewOpacity: Double { 0.5 }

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
