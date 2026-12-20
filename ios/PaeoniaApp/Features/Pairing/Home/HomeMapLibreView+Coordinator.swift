import MapLibre
import Observation
import OSLog
import UIKit

extension HomeMapLibreView {
    final class Coordinator: NSObject, MLNMapViewDelegate {
        var parent: HomeMapLibreView?
        var lastFraming: FramingKey?
        /// The last frame actually shown, including an interrupted move.
        var displayedMarkers: HomeMapMarkers?
        weak var moveLink: CADisplayLink?
        var move: Movement? {
            didSet {
                if move == nil {
                    moveLink?.invalidate()
                    moveLink = nil
                }
            }
        }
        var isLoaded = false
        private var didFail = false
        private(set) var loadTask: Task<Void, Never>?
        private var retryTask: Task<Void, Never>?
        weak var map: MLNMapView?
        var intro = Intro.none {
            didSet { reportLaunchFlight() }
        }
        /// From 0 to 1 as the intro carries the avatars to their places. 1 without an intro.
        /// The map's fade reads it, so each change is published. The camera may not move,
        /// and then MapLibre draws no frame that would publish it.
        var introProgress: Double = 1 {
            didSet {
                guard introProgress != oldValue, let map else { return }
                publishProjection(map)
            }
        }
        /// The intro's points on its first camera. They miss the waiting avatars only where
        /// the camera can't go: closer than street level, or wider than the whole world.
        var introStartPoints = HomeMapAvatarPoints(own: .zero, partner: .zero)
        /// The map points the intro carries under the avatars (`HomeMapLibreView.introAnchors`).
        var introAnchors: HomeMapLibreView.MapPair = (.zero, .zero)
        /// The world the map shows while it waits for both places. The intro flies from it.
        var preview: HomeMapLibreView.PreviewCamera?
        private var projectionTask: Task<Void, Never>?

        /// Frames the map again when the couple, the box or the view's real size changed.
        /// The box must fit inside the view, or the fit has no room and zooms out to the world.
        func frameIfNeeded(_ map: MLNMapView) {
            guard let parent, map.bounds.width > 0 else { return }
            guard let places = parent.places else {
                move = nil
                displayedMarkers = nil
                showPreview(map)
                return
            }
            guard map.bounds.height >= places.framedBox.maxY else { return }
            let key = framingKey(places, map)
            guard key != lastFraming else { return }
            let previous = lastFraming
            lastFraming = key
            self.map = map
            if parent.explorer?.isExploring == true {
                if let previous, !key.hasSameLocations(as: previous) {
                    movePortraits(on: map)
                } else {
                    publishProjection(map)
                }
                return
            }
            guard !holdsIntro(map, isFirstFraming: previous == nil) else { return }
            preview = nil
            if let previous, previous.size == key.size, key.hasSameLocations(as: previous), move != nil {
                // The move reads the new card bounds on its next frame.
                return
            }
            let changesLocation = previous.map { $0.size == key.size && !key.hasSameLocations(as: $0) } ?? false
            followCouple(on: map, animated: changesLocation)
            handOverToExplorer(map)
        }

        /// Lets the person move the map, and moves it back to the couple when they ask.
        func handOverToExplorer(_ map: MLNMapView) {
            guard let explorer = parent?.explorer, explorer.map !== map else { return }
            explorer.attach(map) { [weak self, weak map] in
                guard let self, let map, self.move != nil else { return }
                self.movePortraits(on: map)
            } reframe: { [weak self, weak map] in
                guard let self, let map, let parent = self.parent, let places = parent.places else { return }
                self.lastFraming = self.framingKey(places, map)
                self.followCouple(on: map, animated: true)
            }
        }

        private func framingKey(_ places: Places, _ map: MLNMapView) -> FramingKey {
            FramingKey(
                current: places.current, partner: places.partner, box: places.framedBox,
                size: map.bounds.size, avatarSize: parent?.avatarSize ?? 0, landing: parent?.introSpots?.landing
            )
        }

        // Give SwiftUI time to lay out before the map draws. The render callback
        // also covers the first frame and changes made without animation.
        func mapViewRegionIsChanging(_ mapView: MLNMapView) {
            publishProjection(mapView)
        }

        func mapViewWillStartRenderingFrame(_ mapView: MLNMapView) {
            publishProjection(mapView)
        }

        func publishProjection(_ mapView: MLNMapView) {
            // Camera setters can call the delegate while updateUIView is running.
            // Publish the latest projection after that update, once per run-loop turn.
            guard projectionTask == nil else { return }
            projectionTask = Task { @MainActor [weak self, weak mapView] in
                await Task.yield()
                guard let self else { return }
                self.projectionTask = nil
                guard let mapView else { return }
                self.publishCurrentProjection(mapView)
            }
        }

        private func publishCurrentProjection(_ mapView: MLNMapView) {
            guard let parent, let places = parent.places, lastFraming != nil else { return }
            // During the intro the avatars ride on the points they land on.
            let (own, partner) = if case .none = intro {
                (places.current, places.partner)
            } else {
                (HomeMapLibreView.coordinate(introAnchors.own), HomeMapLibreView.coordinate(introAnchors.partner))
            }
            let points = HomeMapAvatarPoints(
                own: mapView.convert(own, toPointTo: mapView),
                partner: mapView.convert(partner, toPointTo: mapView)
            )
            if case .none = intro { updatePortraits(points, on: mapView) }
            parent.onProjection(HomeMapProjection(
                points: points,
                markers: introProgress == 1 ? displayedMarkers : nil,
                introProgress: introProgress,
                introStart: introStartPoints,
                introFromPreview: preview != nil
            ))
        }

        func mapViewDidFinishLoadingMap(_ mapView: MLNMapView) {
            loadTask?.cancel()
            retryTask?.cancel()
            retryTask = nil
            isLoaded = true
            didFail = false
            parent?.tiles.mapLoaded()
            parent?.onLoaded()
            startIntroIfReady()
        }

        func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: any Error) {
            HomeMapTileStatus.logger.error("MapLibre load failed: \(error.logDescription, privacy: .public)")
            isLoaded = false
            didFail = true
            checkAfterLoadFailure(mapView)
        }

        private func checkAfterLoadFailure(_ mapView: MLNMapView) {
            guard UIApplication.shared.applicationState == .active, let tiles = parent?.tiles else { return }
            let previous = loadTask
            previous?.cancel()
            loadTask = Task { [weak self, weak mapView] in
                await previous?.value
                guard !Task.isCancelled else { return }
                await tiles.mapDidNotLoad()
                guard !Task.isCancelled, let self, let mapView else { return }
                self.reloadIfTilesReturned(mapView)
            }
        }

        /// Checks reachability after a loading delay, without interrupting the renderer.
        /// MapLibre pauses rendering while the app is inactive, so the timer restarts on return.
        func watchLoad() {
            let previous = loadTask
            previous?.cancel()
            guard UIApplication.shared.applicationState == .active else { return }
            loadTask = Task { [weak self] in
                await previous?.value
                guard !Task.isCancelled else { return }
                do {
                    try await Task.sleep(for: HomeMapTileStatus.loadTimeout)
                } catch {
                    return
                }
                guard let self, !self.isLoaded, let tiles = self.parent?.tiles else { return }
                HomeMapTileStatus.logger.notice("Map still loading after 10 active seconds; checking endpoints")
                await tiles.mapDidNotLoad()
            }
        }

        override init() {
            super.init()
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(appDidBecomeActive),
                               name: UIApplication.didBecomeActiveNotification, object: nil)
            center.addObserver(self, selector: #selector(appWillResignActive),
                               name: UIApplication.willResignActiveNotification, object: nil)
        }

        /// The map is still loading and no check of OpenFreeMap has started.
        private var isWaitingForLoad: Bool { parent != nil && !isLoaded && !didFail }

        @objc private func appDidBecomeActive() {
            if didFail, let map { checkAfterLoadFailure(map) }
            if isWaitingForLoad { watchLoad() }
        }

        @objc private func appWillResignActive() {
            retryTask?.cancel()
            retryTask = nil
            loadTask?.cancel()
        }

        func stopWatchingLoad() {
            move = nil
            loadTask?.cancel()
            loadTask = nil
            retryTask?.cancel()
            retryTask = nil
            parent = nil
        }

        /// MapLibre gives up on a style that failed to load. Once a check finds OpenFreeMap
        /// answering again, the map asks for it once more.
        func reloadIfTilesReturned(_ map: MLNMapView) {
            guard didFail, !isLoaded, parent?.tiles.tiles == .available,
                  UIApplication.shared.applicationState == .active, retryTask == nil else { return }
            // An actual style failure needs a reload. Space retries so a reachable but
            // invalid style cannot cause a reload loop, while tunnel recovery stays quick.
            retryTask = Task { [weak self, weak map] in
                do {
                    try await Task.sleep(for: .seconds(3))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                self.retryTask = nil
                guard let map, self.didFail, !self.isLoaded,
                      self.parent?.tiles.tiles == .available,
                      UIApplication.shared.applicationState == .active else { return }
                HomeMapTileStatus.logger.notice("Retrying MapLibre style after a load error")
                self.didFail = false
                self.watchLoad()
                map.reloadStyle(nil)
            }
        }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            HomeMapTileStatus.logger.notice("MapLibre style loaded")
            HomeMapLibreView.recolor(style)
        }
    }
}

/// The clamped map fade-in state during the first half of the launch intro. Once `progress`
/// reaches `1`, it stays unchanged for the rest of the flight and every later pan or zoom.
struct HomeMapIntroFade: Equatable {
    let progress: Double
    let fromPreview: Bool
}

/// The projection the map last drew. A class, so a new one each frame updates only the
/// views that read it.
@Observable
final class HomeMapCamera {
    var projection: HomeMapProjection?
    var introFade: HomeMapIntroFade?

    func update(_ next: HomeMapProjection?) {
        if projection != next {
            projection = next
        }
        let nextFade = next.map {
            HomeMapIntroFade(progress: min(1, $0.introProgress * 2), fromPreview: $0.introFromPreview)
        }
        if introFade != nextFade {
            introFade = nextFade
        }
    }
}

/// The points under the portraits during the intro, and the displayed positions after it.
struct HomeMapProjection: Equatable {
    let points: HomeMapAvatarPoints
    let markers: HomeMapMarkers?
    /// From 0 to 1 while the intro plays (`HomeMapLibreView+Intro`), 1 after.
    let introProgress: Double
    /// The positions on the intro's first camera.
    let introStart: HomeMapAvatarPoints
    /// The intro flies from the faint world of the preview, so the map is already showing.
    let introFromPreview: Bool

    func offsetBy(_ offset: CGSize) -> Self {
        Self(
            points: points.offsetBy(offset),
            markers: markers?.offsetBy(offset),
            introProgress: introProgress, introStart: introStart.offsetBy(offset), introFromPreview: introFromPreview
        )
    }
}
