import MapLibre
import SwiftUI

/// The marker locations are screen positions, after making room for notes and controls.
/// Projecting a new city through the previous camera first would throw a portrait to
/// the edge of the map, then bring it back as the camera caught up.
struct HomeMapMarkers: Equatable {
    let points: HomeMapAvatarPoints
    let heart: Double
    var scale: CGFloat = 1

    func offsetBy(_ offset: CGSize) -> Self {
        Self(points: points.offsetBy(offset), heart: heart, scale: scale)
    }

    /// Past the edge the portrait has faded out. A place several screens
    /// away shouldn't use up the whole animation before the portrait appears.
    func limited(to bounds: CGRect) -> Self {
        Self(points: points.clamped(to: bounds), heart: heart, scale: scale)
    }

    func toward(_ end: Self, by progress: Double) -> Self {
        func slide(_ start: CGPoint, _ end: CGPoint) -> CGPoint {
            CGPoint(x: start.x + (end.x - start.x) * progress, y: start.y + (end.y - start.y) * progress)
        }
        return Self(
            points: HomeMapAvatarPoints(
                own: slide(points.own, end.points.own), partner: slide(points.partner, end.points.partner)
            ),
            heart: heart + (end.heart - heart) * progress,
            scale: scale + (end.scale - scale) * progress
        )
    }
}

/// A delayed render or a trip to the background must not skip a large
/// part of the route. The entrance and live updates share this timing.
final class HomeMapFrameClock {
    private var lastFrame = CACurrentMediaTime()
    private var elapsed: TimeInterval = 0

    func progress(at timestamp: CFTimeInterval, duration: TimeInterval) -> Double {
        elapsed += min(1.0 / 30, max(0, timestamp - lastFrame))
        lastFrame = timestamp
        return min(1, elapsed / duration)
    }
}

/// One frame of either renderer. Both cameras use Web Mercator coordinates.
struct HomeMapFrame: Equatable {
    let center: CGPoint
    let zoom: Double
    let direction: Double
    let markers: HomeMapMarkers

    func toward(_ end: Self, by progress: Double) -> Self {
        // Take the short way across the date line and through north. Blend in map
        // points at the current scale so a long move travels mostly while zoomed out.
        let dx = end.center.x - center.x
        let turn = end.direction - direction
        let levels = zoom - end.zoom
        let fraction = abs(levels) < 0.001 ? progress : (exp2(levels * progress) - 1) / (exp2(levels) - 1)
        let point = CGPoint(
            x: center.x + (dx - dx.rounded()) * fraction,
            y: center.y + (end.center.y - center.y) * fraction
        )
        let heading = direction + (turn - 360 * (turn / 360).rounded()) * progress
        return Self(
            center: point, zoom: zoom - levels * progress, direction: heading,
            markers: markers.toward(end.markers, by: progress)
        )
    }
}

extension HomeMapFrame {
    init(_ framing: HomeMapLibreView.Framing, markers: HomeMapMarkers) {
        center = HomeMapLibreView.mercator(framing.center)
        zoom = framing.zoom
        direction = framing.direction
        self.markers = markers
    }
}

/// A live location change starts where the previous camera and portraits actually are.
/// The destination can still move, for example when a card arrives during the pan.
struct HomeMapMove {
    let start: HomeMapFrame
    private let clock = HomeMapFrameClock()

    func frame(toward end: HomeMapFrame, at timestamp: CFTimeInterval) -> HomeMapFrame? {
        let time = clock.progress(at: timestamp, duration: PaeoniaMotion.homeCameraDuration)
        guard time < 1, !UIAccessibility.isReduceMotionEnabled else { return nil }
        return start.toward(end, by: PaeoniaMotion.standardTiming.value(at: time))
    }
}

extension HomeMapLibreView {
    var markers: HomeMapMarkers? {
        guard let places, let introSpots else { return nil }
        return HomeMapMarkers(points: introSpots.landing, heart: places.isNear ? 1 : 0)
    }
}

extension HomeMapLibreView.Coordinator {
    enum Movement {
        case camera(HomeMapMove)
        case portraits(PortraitMove)
    }

    /// While exploring, a new place moves the portraits alone. Remember
    /// the map points under them so a drag also carries a move in progress.
    struct PortraitMove {
        private let own: CLLocationCoordinate2D
        private let partner: CLLocationCoordinate2D
        private let heart: Double
        private let scale: CGFloat
        private let zoom: Double
        private let clock = HomeMapFrameClock()

        init(from markers: HomeMapMarkers, on map: MLNMapView) {
            let points = markers.points.clamped(to: map.bounds)
            own = map.convert(points.own, toCoordinateFrom: map)
            partner = map.convert(points.partner, toCoordinateFrom: map)
            heart = markers.heart
            scale = markers.scale
            zoom = map.zoomLevel
        }

        func frame(on map: MLNMapView, toward target: HomeMapMarkers) -> HomeMapMarkers? {
            let time = clock.progress(at: CACurrentMediaTime(), duration: PaeoniaMotion.homeCameraDuration)
            guard time < 1, !UIAccessibility.isReduceMotionEnabled else { return nil }
            let points = HomeMapAvatarPoints(
                own: map.convert(own, toPointTo: map), partner: map.convert(partner, toPointTo: map)
            )
            // A pinch can also catch a return while the portraits are growing.
            let size = min(1, scale * exp2(map.zoomLevel - zoom))
            return HomeMapMarkers(points: points, heart: heart, scale: size)
                .toward(target.limited(to: map.bounds), by: PaeoniaMotion.standardTiming.value(at: time))
        }
    }

    func movePortraits(on map: MLNMapView) {
        if let displayedMarkers, !UIAccessibility.isReduceMotionEnabled {
            move = .portraits(PortraitMove(from: displayedMarkers, on: map))
            startMoving()
        } else {
            move = nil
        }
        publishProjection(map)
    }

    func updatePortraits(_ points: HomeMapAvatarPoints, on map: MLNMapView) {
        guard let parent else { return }
        guard parent.explorer?.isExploring == true,
              let target = parent.pinnedMarkers(points, map.zoomLevel, map.direction) else {
            if case .portraits = move { move = nil }
            if move == nil { displayedMarkers = parent.markers }
            return
        }
        if case let .portraits(motion) = move, let frame = motion.frame(on: map, toward: target) {
            displayedMarkers = frame
        } else {
            move = nil
            displayedMarkers = target
        }
    }

    /// Use the same path for a new location and the return from exploring. Both
    /// can be interrupted by another reading or a change in the cards.
    func followCouple(on map: MLNMapView, animated: Bool) {
        guard let parent, let places = parent.places else { return }
        guard animated, parent.introSpots != nil, !UIAccessibility.isReduceMotionEnabled,
              let displayedMarkers else {
            move = nil
            parent.frame(map, places)
            publishProjection(map)
            return
        }
        let start = HomeMapFrame(
            center: HomeMapLibreView.mercator(map.centerCoordinate), zoom: map.zoomLevel,
            direction: map.direction, markers: displayedMarkers.limited(to: map.bounds)
        )
        move = .camera(HomeMapMove(start: start))
        let zoom = HomeMapLibreView.framing(places, in: map.bounds.size).zoom
        map.tileLodZoomShift = HomeMapLibreView.tileDetailShift(zoom: zoom)
        startMoving()
    }

    /// MapLibre can drop a timed move while loading, and doesn't draw a
    /// new frame at all when only the portraits move.
    private func startMoving() {
        guard moveLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(moveTick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        moveLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func moveTick(_ link: CADisplayLink) {
        guard let move, let parent, let places = parent.places, let map else {
            self.move = nil
            return
        }
        guard case let .camera(motion) = move else {
            publishProjection(map)
            return
        }
        let framing = HomeMapLibreView.framing(places, in: map.bounds.size)
        guard let markers = parent.markers,
              let frame = motion.frame(toward: HomeMapFrame(framing, markers: markers), at: link.targetTimestamp) else {
            followCouple(on: map, animated: false)
            return
        }
        displayedMarkers = frame.markers
        map.setCenter(
            HomeMapLibreView.coordinate(frame.center), zoomLevel: frame.zoom,
            direction: HomeMapLibreView.heading(frame.direction), animated: false
        )
        publishProjection(map)
    }
}
