import SwiftUI

/// Applies the map's intro fade opacity in its own modifier so 120 Hz camera projection ticks
/// never rebuild `HomeMapBand`, `HomeMapLibreView`, `tabLight`, `mapMask`, or `mapControls`.
struct HomeMapIntroOpacity: ViewModifier {
    let camera: HomeMapCamera
    let drawsAppleMap: Bool
    let hasCouple: Bool
    let tilesAvailable: Bool
    let reduceMotion: Bool
    let previewedMap: Bool

    func body(content: Content) -> some View {
        content.opacity(opacity)
    }

    private var opacity: Double {
        let previewOpacity = HomeMapLayout<EmptyView, EmptyView, EmptyView, EmptyView>.previewOpacity
        guard !drawsAppleMap else { return 1 }
        guard hasCouple else { return tilesAvailable ? previewOpacity : 0 }
        guard !reduceMotion else { return 1 }
        let fade = camera.introFade
        let start = (fade?.fromPreview ?? previewedMap) ? previewOpacity : 0
        guard let fade else { return start }
        return start + (1 - start) * fade.progress
    }
}

/// Static per-overlay rendering flags bundled to keep `resolve` parameter lists short.
struct HomeMapOverlayFlags {
    let hasCouple: Bool
    let reduceMotion: Bool
    let drawsAppleMap: Bool
    let previewedMap: Bool
    /// How big the faces and the heart were in the row without a map.
    let rowScale: CGFloat

    /// On their way from the row, the faces and the heart go from the size they had there to the map's.
    func scaleFromRow(_ projection: HomeMapProjection?) -> CGFloat {
        guard hasCouple, !reduceMotion, !drawsAppleMap,
              projection?.introFromPreview ?? previewedMap else { return 1 }
        return 1 + (rowScale - 1) * (1 - (projection?.introProgress ?? 0))
    }
}

/// Precomputed static endpoints for a `(couple, metrics)` pair so 120 Hz camera ticks only
/// interpolate and clamp points instead of copying `HomeMapLayout` or running Mercator framing.
struct HomeMapEndpointCache {
    let waiting: HomeMapAvatarPoints
    let landing: HomeMapAvatarPoints?

    func resolve(
        flags: HomeMapOverlayFlags,
        explorer: HomeMapExplorer,
        appleMotion: HomeAppleMap.Motion,
        projection: HomeMapProjection?,
        metrics: HomeMapMetrics
    ) -> HomeMapAvatarPoints {
        guard flags.hasCouple, let landing else { return waiting }
        if flags.reduceMotion && explorer.start == nil { return landing }
        if flags.drawsAppleMap {
            if let markers = appleMotion.frame?.markers {
                return markers.points.clamped(to: metrics.avatarBounds)
            }
            return flags.previewedMap ? waiting : landing
        }
        // On launch the map flies in behind the portraits. Only carry them
        // along if they were already visible in the row before sharing began.
        guard let projection, projection.introProgress > 0 else {
            return (projection?.introFromPreview ?? flags.previewedMap) ? waiting : landing
        }
        if projection.introProgress < 1 {
            guard projection.introFromPreview else { return landing }
            return projection.points.duringIntro(
                rawStart: projection.introStart,
                waiting: waiting,
                rawEnd: landing,
                end: landing,
                progress: projection.introProgress
            ).kept(inside: metrics.avatarBounds)
        }
        guard let points = projection.markers?.points else { return landing }
        return explorer.start == nil ? points.clamped(to: metrics.avatarBounds) : points
    }
}

/// Hosts both map portraits without reading `HomeMapCamera.projection` in its own `body`.
/// Each portrait receives a dedicated `ViewModifier` so 120 Hz camera ticks only update
/// transform/opacity on the cached `Content` handle instead of re-diffing `AnyView` subtrees.
struct HomeMapAvatarsOverlay: View {
    let own: AnyView
    let partner: AnyView
    let hasCouple: Bool
    let metrics: HomeMapMetrics
    let endpoints: HomeMapEndpointCache
    let avatarSize: CGFloat
    let drawsAppleMap: Bool
    let reduceMotion: Bool
    let previewedMap: Bool
    let camera: HomeMapCamera
    let appleMotion: HomeAppleMap.Motion
    let explorer: HomeMapExplorer
    let rowScale: CGFloat

    var body: some View {
        let flags = HomeMapOverlayFlags(
            hasCouple: hasCouple, reduceMotion: reduceMotion,
            drawsAppleMap: drawsAppleMap, previewedMap: previewedMap, rowScale: rowScale
        )
        own
            .modifier(HomeMapOwnPortraitModifier(
                flags: flags, metrics: metrics, endpoints: endpoints,
                camera: camera, appleMotion: appleMotion, explorer: explorer
            ))
            .zIndex(1)
        partner
            .modifier(HomeMapPartnerPortraitModifier(
                flags: flags, metrics: metrics, endpoints: endpoints, avatarSize: avatarSize,
                camera: camera, appleMotion: appleMotion, explorer: explorer
            ))
    }
}

private struct HomeMapOwnPortraitModifier: ViewModifier {
    let flags: HomeMapOverlayFlags
    let metrics: HomeMapMetrics
    let endpoints: HomeMapEndpointCache
    let camera: HomeMapCamera
    let appleMotion: HomeAppleMap.Motion
    let explorer: HomeMapExplorer

    func body(content: Content) -> some View {
        let projection = flags.drawsAppleMap ? nil : camera.projection
        let points = endpoints.resolve(
            flags: flags, explorer: explorer, appleMotion: appleMotion, projection: projection, metrics: metrics
        )
        content
            .environment(\.storyFaceScale, flags.scaleFromRow(projection))
            .scaleEffect(projection?.markers?.scale ?? 1)
            .opacity(metrics.avatarOpacity(at: points.own))
            .position(.zero)
            .offset(x: points.own.x, y: points.own.y)
    }
}

private struct HomeMapPartnerPortraitModifier: ViewModifier {
    let flags: HomeMapOverlayFlags
    let metrics: HomeMapMetrics
    let endpoints: HomeMapEndpointCache
    let avatarSize: CGFloat
    let camera: HomeMapCamera
    let appleMotion: HomeAppleMap.Motion
    let explorer: HomeMapExplorer

    func body(content: Content) -> some View {
        let projection = flags.drawsAppleMap ? nil : camera.projection
        let points = endpoints.resolve(
            flags: flags, explorer: explorer, appleMotion: appleMotion, projection: projection, metrics: metrics
        )
        let scale = projection?.markers?.scale ?? 1
        let faceScale = flags.scaleFromRow(projection)
        let behind = min(1, max(0, points.separation / max(avatarSize * scale * faceScale, 1) - 0.35))
        content
            .environment(\.partnerStatusEdge, points.partnerOuterEdge)
            .environment(\.storyMarkerLabelOpacity, labelOpacity(points, scale: scale))
            .environment(\.storyFaceScale, faceScale)
            .scaleEffect(scale)
            .opacity(metrics.avatarOpacity(at: points.partner) * behind)
            .position(.zero)
            .offset(x: points.partner.x, y: points.partner.y)
    }

    private func labelOpacity(_ points: HomeMapAvatarPoints, scale: CGFloat) -> Double {
        let width = min(
            metrics.avatarBounds.width, 2 * metrics.markers.halfWidth + PaeoniaSpacing.space8,
            metrics.markers.heartReach.total
        )
        let height = metrics.markers.above + metrics.markers.below + PaeoniaSpacing.space8
        let overlap = min(
            width * scale - abs(points.own.x - points.partner.x),
            height * scale - abs(points.own.y - points.partner.y)
        )
        return min(1, max(0, 1 - overlap / max(1, avatarSize * scale / 2)))
    }
}

/// Hosts the map heart and flying kisses without reading `HomeMapCamera.projection` in its
/// own `body`: the heart's `MinuteView` stays cached behind a `ViewModifier`, and `KissLayer`
/// reads `camera.projection` only while a kiss is actively in flight.
struct HomeMapHeartOverlay<Heart: View>: View {
    let couple: HomeMapCouple
    let metrics: HomeMapMetrics
    let endpoints: HomeMapEndpointCache
    let avatarSize: CGFloat
    let hasHearts: Bool
    let drawsAppleMap: Bool
    let reduceMotion: Bool
    let previewedMap: Bool
    let camera: HomeMapCamera
    let appleMotion: HomeAppleMap.Motion
    let explorer: HomeMapExplorer
    let flights: HeartFlights
    let rowScale: CGFloat
    let heart: Heart

    var body: some View {
        let flags = HomeMapOverlayFlags(
            hasCouple: true, reduceMotion: reduceMotion,
            drawsAppleMap: drawsAppleMap, previewedMap: previewedMap, rowScale: rowScale
        )
        if hasHearts {
            HomeMapTogetherHeart(couple: couple, heart: heart)
                .modifier(HomeMapHeartPlacementModifier(
                    couple: couple, flags: flags, metrics: metrics, endpoints: endpoints,
                    avatarSize: avatarSize, camera: camera, appleMotion: appleMotion, explorer: explorer
                ))
        }
        KissLayer(
            start: endpoints.waiting.own,
            end: endpoints.waiting.partner,
            tapKisses: flights.kisses,
            liveEndpoints: {
                let projection = drawsAppleMap ? nil : camera.projection
                let resolved = endpoints.resolve(
                    flags: flags, explorer: explorer, appleMotion: appleMotion,
                    projection: projection, metrics: metrics
                )
                return (resolved.own, resolved.partner)
            }
        )
        .allowsHitTesting(false)
    }
}

private struct HomeMapHeartPlacementModifier: ViewModifier {
    let couple: HomeMapCouple
    let flags: HomeMapOverlayFlags
    let metrics: HomeMapMetrics
    let endpoints: HomeMapEndpointCache
    let avatarSize: CGFloat
    let camera: HomeMapCamera
    let appleMotion: HomeAppleMap.Motion
    let explorer: HomeMapExplorer

    func body(content: Content) -> some View {
        let projection = flags.drawsAppleMap ? nil : camera.projection
        let points = endpoints.resolve(
            flags: flags, explorer: explorer, appleMotion: appleMotion, projection: projection, metrics: metrics
        )
        let markers = flags.drawsAppleMap ? appleMotion.frame?.markers : projection?.markers
        let room = (points.separation - avatarSize) / HomeStoriesStrip.heartGap
        let rowHeartFade = (!flags.drawsAppleMap && !flags.reduceMotion
            && (projection?.introFromPreview ?? flags.previewedMap))
            ? max(0, 1 - (projection?.introProgress ?? 0) * 3) : 0
        let heartOpacity = markers.map { $0.heart * min(1, max(0, room)) } ?? (couple.isNear ? 1 : rowHeartFade)
        let isVisible = heartOpacity > 0
        // Where it covers as much of either portrait, which is off the middle beside a frame.
        let reach = metrics.markers.heartReach
        let share = reach.total > 0 ? reach.own / reach.total : 0.5
        let middle = isVisible
            ? CGPoint(
                x: points.own.x + (points.partner.x - points.own.x) * share,
                y: points.own.y + (points.partner.y - points.own.y) * share
            )
            : .zero
        content
            .scaleEffect(flags.scaleFromRow(projection))
            .opacity(isVisible ? metrics.avatarOpacity(at: middle) * heartOpacity : 0)
            .position(.zero)
            .offset(x: middle.x, y: middle.y)
            .allowsHitTesting(isVisible && couple.isNear)
    }
}

private struct HomeMapTogetherHeart<Heart: View>: View {
    let couple: HomeMapCouple
    let heart: Heart

    var body: some View {
        // Together, the bar leaves the distance out and this heart says it, so VoiceOver
        // hears it here. A day-old place stops reading as together while the screen stays open.
        MinuteView { now in
            heart
                .accessibilityValue(couple.isTogether(at: now)
                    ? Text(.homeMapTogetherAccessibility) : Text(verbatim: ""))
                .accessibilityIdentifier("home.map.heart")
        }
    }
}
