import CoreLocation
import SwiftUI

struct HomeMapAvatarPoints: Equatable {
    let own: CGPoint
    let partner: CGPoint

    var separation: CGFloat { hypot(partner.x - own.x, partner.y - own.y) }

    /// The side of the partner's portrait away from yours, where their status bubbles go.
    var partnerOuterEdge: HorizontalEdge {
        // A north-south line reaches zero horizontal separation as the map
        // returns north up. Keep the side it approached from, badges included.
        if partner.x == own.x { return partner.y < own.y ? .leading : .trailing }
        return partner.x < own.x ? .leading : .trailing
    }

    /// Holds each avatar inside the open map. Near a pole, both places can be
    /// far past one edge. Project them toward the center together so a small
    /// turn doesn't sweep both avatars along that edge.
    func kept(inside bounds: CGRect) -> Self {
        let overflow = max(
            0, bounds.minY - max(own.y, partner.y), min(own.y, partner.y) - bounds.maxY,
            bounds.minX - max(own.x, partner.x), min(own.x, partner.x) - bounds.maxX
        )
        guard overflow > 0 else { return clamped(to: bounds) }
        let span = max(bounds.width, bounds.height, 1)
        let scale = span / (span + 2 * overflow)
        func project(_ point: CGPoint) -> CGPoint {
            CGPoint(x: bounds.midX + (point.x - bounds.midX) * scale, y: bounds.midY + (point.y - bounds.midY) * scale)
        }
        return Self(own: project(own), partner: project(partner)).clamped(to: bounds)
    }

    /// A frame between two already fitted positions can outlast a card or
    /// title resize. Keep it inside the new edges without changing its scale.
    func clamped(to bounds: CGRect) -> Self {
        func clamp(_ point: CGPoint) -> CGPoint {
            CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX), y: min(max(point.y, bounds.minY), bounds.maxY))
        }
        return Self(own: clamp(own), partner: clamp(partner))
    }

    func offsetBy(_ offset: CGSize) -> Self {
        Self(
            own: CGPoint(x: own.x + offset.width, y: own.y + offset.height),
            partner: CGPoint(x: partner.x + offset.width, y: partner.y + offset.height)
        )
    }

    /// Where the avatars are while the person looks around, with these as their places
    /// on the map now. Each keeps the offset `spaced` gave it on the camera the person
    /// started from, where the two places sat around `middle`. That offset turns with the
    /// map and shrinks with it as it zooms out, so the avatars stay where they were on the
    /// map and come together when they get small. `zoomChange` is the map's scale against
    /// that camera, and `turn` how far it has turned on screen, clockwise in radians.
    func pinned(zoomChange: CGFloat, turn: CGFloat, around middle: CGPoint, spaced: (Self) -> Self) -> Self {
        let between = CGPoint(x: partner.x - own.x, y: partner.y - own.y).rotated(by: -turn)
        let half = CGPoint(x: between.x / zoomChange / 2, y: between.y / zoomChange / 2)
        let atStart = Self(
            own: CGPoint(x: middle.x - half.x, y: middle.y - half.y),
            partner: CGPoint(x: middle.x + half.x, y: middle.y + half.y)
        )
        let spacedAtStart = spaced(atStart)
        let shrink = min(1, zoomChange)
        func moved(_ point: CGPoint, from start: CGPoint, to spot: CGPoint) -> CGPoint {
            let offset = CGPoint(x: spot.x - start.x, y: spot.y - start.y).rotated(by: turn)
            return CGPoint(x: point.x + offset.x * shrink, y: point.y + offset.y * shrink)
        }
        return Self(
            own: moved(own, from: atStart.own, to: spacedAtStart.own),
            partner: moved(partner, from: atStart.partner, to: spacedAtStart.partner)
        )
    }

    /// Where the avatars are while the intro plays, with these as their places on the map
    /// now. They turn and zoom with the map. They start where they waited and end on their
    /// spaced-out spots, so the difference from their places on the map shifts from one to
    /// the other. Their midpoint slides straight across, since MapLibre keeps the poles out
    /// of sight by moving a far-out, turned camera.
    func duringIntro(
        rawStart: Self,
        waiting: Self,
        rawEnd: Self,
        end: Self,
        progress: Double
    ) -> Self {
        let waiting = HomeMapPairShape(waiting)
        let end = HomeMapPairShape(end)
        let shape = HomeMapPairShape(self)
            .applying(HomeMapPairShape(rawStart).change(to: waiting), times: 1 - progress)
            .applying(HomeMapPairShape(rawEnd).change(to: end), times: progress)
        let slide = waiting.change(to: end).mid
        let mid = CGPoint(x: waiting.mid.x + slide.x * progress, y: waiting.mid.y + slide.y * progress)
        return HomeMapPairShape(mid: mid, logDistance: shape.logDistance, angle: shape.angle).points
    }
}

/// Two avatars as their midpoint, how far apart they are and which way the partner is.
struct HomeMapPairShape {
    let mid: CGPoint
    /// The natural log of the distance in points, so a change scales it.
    let logDistance: Double
    /// In radians, from the person to the partner.
    let angle: Double

    init(mid: CGPoint, logDistance: Double, angle: Double) {
        self.mid = mid
        self.logDistance = logDistance
        self.angle = angle
    }

    init(_ points: HomeMapAvatarPoints) {
        let dx = Double(points.partner.x - points.own.x)
        let dy = Double(points.partner.y - points.own.y)
        self.init(
            mid: CGPoint(x: (points.own.x + points.partner.x) / 2, y: (points.own.y + points.partner.y) / 2),
            logDistance: log(max(hypot(dx, dy), 1)),
            angle: atan2(dy, dx)
        )
    }

    var points: HomeMapAvatarPoints {
        let half = exp(logDistance) / 2
        let step = CGPoint(x: half * cos(angle), y: half * sin(angle))
        return HomeMapAvatarPoints(
            own: CGPoint(x: mid.x - step.x, y: mid.y - step.y),
            partner: CGPoint(x: mid.x + step.x, y: mid.y + step.y)
        )
    }

    /// What turns this shape into `other`, turning the short way round.
    func change(to other: Self) -> Self {
        var turn = (other.angle - angle).truncatingRemainder(dividingBy: 2 * .pi)
        if turn > .pi { turn -= 2 * .pi } else if turn <= -.pi { turn += 2 * .pi }
        return Self(
            mid: CGPoint(x: other.mid.x - mid.x, y: other.mid.y - mid.y),
            logDistance: other.logDistance - logDistance,
            angle: turn
        )
    }

    func applying(_ change: Self, times fraction: Double) -> Self {
        Self(
            mid: CGPoint(x: mid.x + change.mid.x * fraction, y: mid.y + change.mid.y * fraction),
            logDistance: logDistance + change.logDistance * fraction,
            angle: angle + change.angle * fraction
        )
    }
}

struct HomeMapCouple {
    let current: LocationPoint
    let partner: LocationPoint
    let locations: HomeMapLocations
    let partnerWasStaleAtLastRefresh: Bool

    /// Within a stone's throw on fresh places. A place from a day ago or more says nothing about now,
    /// so it never reads as together.
    func isTogether(at now: Date) -> Bool {
        CoupleMapFraming.areTogether(
            current: current.coordinate,
            partner: partner.coordinate,
            partnerIsStale: LocationDisplayRecency.resolve(
                capturedAt: partner.capturedAt, now: now, wasStaleAtLastRefresh: partnerWasStaleAtLastRefresh
            ) == .stale
        )
    }

    /// The location pair caches the city view decision so a camera tick
    /// does not measure the distance again.
    var isNear: Bool { locations.isNear }
}

/// The screen the page sits in, in the scroll content's coordinates, which start at the top
/// of the screen.
struct HomeMapScreen {
    let width: CGFloat
    /// The system's side margin, where the cards start.
    let sideMargin: CGFloat
    /// The safe area's sides, such as a tab bar down the side, which the map runs under.
    let leadingInset: CGFloat
    let trailingInset: CGFloat
    let topInset: CGFloat
    var additionalHeaderHeight: CGFloat
    /// Where the safe area ends, at the top of the tab bar.
    let visibleBottom: CGFloat
    /// The tab bar's height, from `visibleBottom` to the screen's bottom edge.
    let bottomInset: CGFloat
    /// Where the column of cards over the map's leading side ends, on a wide iPad. Nil on
    /// the phone, where the cards follow the map.
    let cardsColumnEnd: CGFloat?

    init(geo: GeometryProxy, additionalHeaderHeight: CGFloat, cardsColumnEnd: CGFloat?) {
        width = geo.size.width
        sideMargin = geo.contentMargins(for: .container, edges: .leading).leading
        leadingInset = geo.safeAreaInsets.leading
        trailingInset = geo.safeAreaInsets.trailing
        topInset = geo.safeAreaInsets.top
        self.additionalHeaderHeight = additionalHeaderHeight
        visibleBottom = topInset + geo.size.height
        bottomInset = geo.safeAreaInsets.bottom
        self.cardsColumnEnd = cardsColumnEnd
    }

    /// The bottom of the bar's row, which Home draws itself on the phone. Beside a column of
    /// cards, the navigation bar holds the buttons, and the row under it holds only the
    /// distance over the open map.
    var barBottom: CGFloat {
        cardsColumnEnd == nil
            ? topInset + PaeoniaSpacing.compactButtonHeight + additionalHeaderHeight
            : topInset + PaeoniaSpacing.space8 + PaeoniaSpacing.compactButtonHeight + additionalHeaderHeight
    }

    /// The part of the screen where nothing covers the map: under the bar and above `cardsTop`
    /// on the phone, and beside the column of cards down to the tab bar on a wide iPad.
    func openMap(cardsTop: CGFloat) -> CGRect {
        let minX = cardsColumnEnd ?? 0
        let maxY = cardsColumnEnd == nil ? cardsTop : visibleBottom + PaeoniaSpacing.space16
        return CGRect(x: minX, y: barBottom, width: width - minX, height: max(maxY - barBottom, 1))
    }

    /// The page's height when the cards fit. It ends at the top of the tab bar.
    var fillHeight: CGFloat { visibleBottom }
    /// At least room for the avatars, plus the fade.
    func shortestBand(for markers: StoryMarkerMeasurements) -> CGFloat {
        max(
            topInset + additionalHeaderHeight + 212,
            barBottom + PaeoniaSpacing.space8 + markers.above + markers.below
        ) + HomeMapMetrics.fadeHeight
    }
    /// The map view's own height: the tallest the band can be.
    var mapHeight: CGFloat { visibleBottom + HomeMapMetrics.fadeHeight }
    /// The screen's width, under the safe area's sides too.
    var fullWidth: CGFloat { leadingInset + width + trailingInset }
    /// How far the map view reaches past the screen's sides and top. While a zoom cover is
    /// up, iOS shrinks the scroll view that holds the cover's source card to about 91%, so
    /// without this the map's edges would show inside the screen. The scroll view hides it
    /// at rest. The map's own points start this far up and to the leading side of the page's,
    /// which starts after the safe area's leading side.
    var mapBleed: CGSize {
        CGSize(width: screenBleed + leadingInset, height: ((visibleBottom + bottomInset) * 0.06).rounded())
    }
    /// How far the map view reaches past the page's trailing side.
    var mapTrailingBleed: CGFloat { screenBleed + trailingInset }
    private var screenBleed: CGFloat { (fullWidth * 0.06).rounded() }
    var mapViewSize: CGSize {
        CGSize(width: mapBleed.width + width + mapTrailingBleed, height: mapHeight + mapBleed.height)
    }
    /// Takes a point in the map view's points to the page's.
    var pageOffset: CGSize { CGSize(width: -mapBleed.width, height: -mapBleed.height) }
}

struct HomeMapMetrics {
    nonisolated static let fadeHeight: CGFloat = 260
    nonisolated static var cardsOverlap: CGFloat { fadeHeight - PaeoniaSpacing.space16 }

    let screen: HomeMapScreen
    let bandHeight: CGFloat
    /// The bottom of the last row where the map is fully shown.
    let framedBottom: CGFloat
    /// Where the avatars' centers may go, in the map's coordinates.
    let framedBox: CGRect
    /// Portrait centers that keep each marker's note, frame and action clear of the bar
    /// and the first card.
    let avatarBounds: CGRect
    let markers: StoryMarkerMeasurements
    /// How far past `avatarBounds` an avatar fades out while the person looks around. It is
    /// gone by the time its middle reaches the screen's side.
    let avatarFade: CGFloat

    /// The fade starts a little above the cards and runs to the bottom of the band.
    var fadeLength: CGFloat { Self.fadeHeight + 20 }

    init(
        screen: HomeMapScreen, bandHeight: CGFloat, avatarSize: CGFloat, isNear: Bool,
        markerMeasurements: StoryMarkerMeasurements
    ) {
        self.screen = screen
        markers = markerMeasurements
        self.bandHeight = max(0, bandHeight)
        framedBottom = max(0, bandHeight - Self.fadeHeight)
        // Keep the entire marker between the bar and the cards, including its action.
        let open = screen.openMap(cardsTop: framedBottom + PaeoniaSpacing.space16)
        let half = avatarSize / 2
        // An avatar's edge never comes closer to the open map's sides than the cards do.
        let sideMargin = screen.sideMargin
        let halfWidth = max(half, markerMeasurements.halfWidth)
        let top = open.minY + PaeoniaSpacing.space8 + max(half, markerMeasurements.above)
        let bottom = open.maxY - PaeoniaSpacing.space16 - max(half, markerMeasurements.below)
        avatarFade = half + sideMargin
        avatarBounds = CGRect(
            x: open.minX + halfWidth + sideMargin,
            y: top,
            width: max(open.width - 2 * halfWidth - 2 * sideMargin, 1),
            height: max(bottom - top, 1)
        )
        if isNear {
            framedBox = CGRect(x: open.minX, y: (top + bottom) / 2 - 1, width: open.width, height: 2)
        } else {
            // Frame the places on the map independently of the controls' safe bounds.
            let margin = PaeoniaSpacing.space8 + PaeoniaSpacing.compactButtonHeight + half
            let mapTop = open.minY + margin
            let mapBottom = open.maxY - margin
            let side = half + sideMargin
            framedBox = CGRect(
                x: open.minX + side, y: mapTop, width: open.width - 2 * side, height: max(mapBottom - mapTop, 1)
            )
        }
    }

    /// How far down faces that sit at the top of the open map reach, with what is written around them.
    static func facesEnd(_ screen: HomeMapScreen, _ markers: StoryMarkerMeasurements, avatarSize: CGFloat) -> CGFloat {
        screen.barBottom + PaeoniaSpacing.space8
            + max(avatarSize / 2, markers.above) + max(avatarSize / 2, markers.below)
    }

    /// What today's question keeps clear above its first line, which looks like part of the map.
    nonisolated static let questionInset: CGFloat = 24

    /// How far up today's question moves while the faces sit together, so there is as much room over it as
    /// under it. The faces keep their place in the middle of the open map, so half the room they leave is
    /// under them. `inset` is what the first card keeps clear above its content.
    nonisolated static func questionLift(framedBottom: CGFloat, facesEnd: CGFloat, inset: CGFloat) -> CGFloat {
        (max(0, framedBottom - facesEnd) / 2 + inset) / 2
    }

    /// 1 while an avatar centered at `point` is on the open map, down to 0 as it leaves.
    func avatarOpacity(at point: CGPoint) -> Double {
        let outside = max(
            avatarBounds.minX - point.x, point.x - avatarBounds.maxX,
            avatarBounds.minY - point.y, point.y - avatarBounds.maxY, 0
        )
        return max(0, 1 - outside / avatarFade)
    }
}

extension HomeMapLayout {
    func questionLift(_ metrics: HomeMapMetrics) -> CGFloat {
        guard cardsColumnWidth == nil else { return 0 }
        return HomeMapMetrics.questionLift(
            framedBottom: metrics.framedBottom,
            facesEnd: HomeMapMetrics.facesEnd(metrics.screen, metrics.markers, avatarSize: avatarSize),
            inset: cardsInset
        )
    }

    func places(_ couple: HomeMapCouple, _ metrics: HomeMapMetrics) -> HomeMapLibreView.Places {
        HomeMapLibreView.Places(
            locations: couple.locations,
            framedBox: metrics.framedBox.offsetBy(dx: metrics.screen.mapBleed.width, dy: metrics.screen.mapBleed.height)
        )
    }

    /// The map view's framing, with the avatars' places in the page's points.
    func framing(_ couple: HomeMapCouple, _ metrics: HomeMapMetrics) -> HomeMapLibreView.Framing {
        let screen = metrics.screen
        let framing = HomeMapLibreView.framing(places(couple, metrics), in: screen.mapViewSize)
        let points = HomeMapAvatarPoints(own: framing.own, partner: framing.partner).offsetBy(screen.pageOffset)
        return HomeMapLibreView.Framing(
            center: framing.center, zoom: framing.zoom, direction: framing.direction,
            own: points.own, partner: points.partner
        )
    }
}
