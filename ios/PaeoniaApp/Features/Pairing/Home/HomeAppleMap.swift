import MapKit
import SwiftUI

/// Apple Maps under a wide iPad's column of cards while OpenFreeMap can't draw. It shows what
/// `HomeMapLibreView` would, on the same Web Mercator map, so the avatars land on their places
/// without a projection to read them from. MapKit frames its camera inside its layout margins
/// and puts its logo and Legal link in their corner, so the margins are the open map beside
/// the column. The person can't move it.
struct HomeAppleMap: View {
    let camera: Camera
    /// The open map, as insets from the map view's edges.
    let margins: NSDirectionalEdgeInsets

    /// How tall the strip is where MapKit puts its logo and Legal link, which nothing may cover.
    static let attributionHeight: CGFloat = 44

    /// A MapLibre camera (its center, its zoom, where the world is `512 * 2^zoom` points wide,
    /// and its bearing) for a view of `viewSize`, and the part of that view MapKit frames.
    struct Camera: Equatable {
        let latitude: Double
        let longitude: Double
        let zoom: Double
        let direction: Double
        /// From the MapLibre view's middle to the framed part's middle, in points on screen.
        let offset: CGSize

        init(_ framing: HomeMapLibreView.Framing, viewSize: CGSize, area: CGRect) {
            latitude = framing.center.latitude
            longitude = framing.center.longitude
            zoom = framing.zoom
            direction = framing.direction
            offset = CGSize(width: area.midX - viewSize.width / 2, height: area.midY - viewSize.height / 2)
        }

        /// Screen points per `MKMapPoint`.
        var scale: Double { 512 * pow(2, zoom) / MKMapSize.world.width }

        /// The framed part's middle: the MapLibre center moved by `offset`, turned back onto
        /// the north-up map the way `HomeMapLibreView.camera` turns the map onto the screen.
        var center: MKMapPoint {
            let turn = direction * .pi / 180
            let dx = Double(offset.width), dy = Double(offset.height)
            let start = MKMapPoint(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
            return MKMapPoint(
                x: start.x + (dx * cos(turn) - dy * sin(turn)) / scale,
                y: start.y + (dx * sin(turn) + dy * cos(turn)) / scale
            )
        }
    }

    var body: some View {
        Representable(camera: camera, margins: margins)
            // Like the map card's snapshot: MapKit has no tintable style.
            .grayscale(1)
            .colorMultiply(PaeoniaPalette.petalLight)
    }

    private struct Representable: UIViewRepresentable {
        let camera: Camera
        let margins: NSDirectionalEdgeInsets

        func makeUIView(context: Context) -> FramedMapView {
            let map = FramedMapView()
            let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
            configuration.pointOfInterestFilter = .excludingAll
            map.preferredConfiguration = configuration
            map.overrideUserInterfaceStyle = .dark
            map.isScrollEnabled = false
            map.isZoomEnabled = false
            map.isRotateEnabled = false
            map.isPitchEnabled = false
            map.showsCompass = false
            map.showsUserLocation = false
            map.insetsLayoutMarginsFromSafeArea = false
            return map
        }

        func updateUIView(_ map: FramedMapView, context: Context) {
            map.directionalLayoutMargins = margins
            map.framing = camera
        }
    }
}

/// Puts the camera on the view once it has a size, and again when either changes.
private final class FramedMapView: MKMapView {
    var framing: HomeAppleMap.Camera? {
        didSet { applyFraming() }
    }
    private var applied: (camera: HomeAppleMap.Camera, size: CGSize)?

    /// What MapKit frames: the view inside its layout margins.
    private var framedSize: CGSize { bounds.inset(by: layoutMargins).size }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyFraming()
    }

    private func applyFraming() {
        let size = framedSize
        guard let framing, size.width > 0, size.height > 0 else { return }
        if let applied, applied.camera == framing, applied.size == size { return }
        applied = (framing, size)
        let width = size.width / framing.scale
        let height = size.height / framing.scale
        let center = framing.center
        // A turned map takes a rect as the box around what it shows, so it sets the zoom
        // facing north.
        if camera.heading != 0 {
            setCamera(
                MKMapCamera(
                    lookingAtCenter: centerCoordinate, fromDistance: camera.centerCoordinateDistance,
                    pitch: 0, heading: 0
                ),
                animated: false
            )
        }
        setVisibleMapRect(
            MKMapRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height),
            animated: false
        )
        setCamera(
            MKMapCamera(
                lookingAtCenter: center.coordinate, fromDistance: camera.centerCoordinateDistance,
                pitch: 0, heading: framing.direction
            ),
            animated: false
        )
    }
}

extension HomeMapScreen {
    /// The screen beside the column of cards, from its top to the top of the home indicator,
    /// in the map view's points.
    var openMapInMapView: CGRect {
        let columnEnd = cardsColumnEnd ?? 0
        return CGRect(
            x: mapBleed.width + columnEnd, y: mapBleed.height, width: width - columnEnd, height: visibleBottom
        )
    }

    /// `openMapInMapView` as insets from the map view's edges.
    var openMapMargins: NSDirectionalEdgeInsets {
        let open = openMapInMapView
        return NSDirectionalEdgeInsets(
            top: open.minY, leading: open.minX,
            bottom: mapViewSize.height - open.maxY, trailing: mapViewSize.width - open.maxX
        )
    }
}
