import MapKit
import SwiftUI
import UIKit

/// "Our places" at the top of the Memories timeline, once something is on the map. It is
/// laid out like a memory card with a photo, with a still of the map and its pins where
/// the photo would be, and opens the map.
struct MemoriesMapCard: View {
    let content: MemoriesMapContent
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            PaeoniaCard {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                        text
                        map
                    }
                } else {
                    HStack(alignment: .top, spacing: PaeoniaSpacing.space16) {
                        text
                            .frame(maxWidth: .infinity, alignment: .leading)
                        map
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous))
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text(.memoriesMapOpenAccessibility))
    }

    /// Set like a memory: the title, the places where a memory has its note, and the
    /// totals where a memory has its place.
    private var text: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Text(.memoriesMapTitle)
                .font(PaeoniaTypography.title)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: placeNames)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: summary)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaMemory)
        }
    }

    /// "Oslo, Copenhagen, Paris and 8 more", newest first. A list of four names reads
    /// better than "and 1 more", so four show in full.
    private var placeNames: String {
        let names = content.placeNames
        let shown = names.count <= 4 ? names : Array(names.prefix(3))
        let rest = names.count - shown.count
        let items = rest > 0 ? shown + [String(localized: .memoriesMapCardMore(rest.formatted()))] : shown
        return items.formatted(.list(type: .and))
    }

    /// "4 countries · 11 cities" once there is a second city, and how many pins until then.
    private var summary: String {
        let totals = content.totals
        if totals.isWorthShowing { return totals.line }
        let count = content.placed.count
        return String(localized: count == 1 ? .memoriesMapPlaceCountOne : .memoriesMapPlaceCount(count.formatted()))
    }

    private var map: some View {
        GeometryReader { geometry in
            MemoriesMapStill(places: content.placed.map(\.place), side: geometry.size.width)
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// A dark map still framing every place, with a dot on each. The dots are placed from the
/// map rect, so they show at once, and offline, while the map fades in when it is ready.
private struct MemoriesMapStill: View {
    let places: [MemoryPlace]
    let side: CGFloat

    /// The still and the rect it shows, so a moved pin never sits on the old map.
    @State private var still: (rect: MKMapRect, image: UIImage)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A single place, or places close together, still show their streets around them.
    private static let minimumSpanMeters: Double = 3_000
    /// The pins fill the middle of the square, so a dot on the edge stays whole.
    private static let padding: Double = 1.6

    var body: some View {
        let rect = Self.rect(for: places)
        ZStack(alignment: .topLeading) {
            Color.paeoniaBackgroundSecondary
            if let still, MKMapRectEqualToRect(still.rect, rect) {
                Image(uiImage: still.image)
                    .resizable()
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
            ForEach(Array(places.enumerated()), id: \.offset) { _, place in
                Circle()
                    .fill(PaeoniaPalette.petalLight)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color.paeoniaMemory, lineWidth: 2))
                    .position(Self.point(place, in: rect, side: side))
            }
        }
        .frame(width: side, height: side)
        .task(id: "\(rect.origin.x),\(rect.origin.y),\(rect.size.width),\(side)") {
            guard side > 0, still.map({ MKMapRectEqualToRect($0.rect, rect) }) != true else { return }
            guard let image = await Self.snapshot(rect, side: side), !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { still = (rect, image) }
        }
    }

    /// A square around every place, no smaller than `minimumSpanMeters` and no bigger than
    /// the world, kept on the map so MapKit shows that rect.
    private static func rect(for places: [MemoryPlace]) -> MKMapRect {
        let points = places.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) }
        guard let first = points.first else { return .world }
        let bounds = points.dropFirst().reduce(MKMapRect(origin: first, size: MKMapSize())) { rect, point in
            rect.union(MKMapRect(origin: point, size: MKMapSize()))
        }
        let minimum = minimumSpanMeters * MKMapPointsPerMeterAtLatitude(first.coordinate.latitude)
        let world = MKMapSize.world
        let side = min(max(max(bounds.width, bounds.height) * padding, minimum), world.height)
        let x = min(max(0, bounds.midX - side / 2), world.width - side)
        let y = min(max(0, bounds.midY - side / 2), world.height - side)
        return MKMapRect(x: x, y: y, width: side, height: side)
    }

    private static func point(_ place: MemoryPlace, in rect: MKMapRect, side: CGFloat) -> CGPoint {
        let point = MKMapPoint(CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude))
        return CGPoint(x: (point.x - rect.minX) / rect.width * side, y: (point.y - rect.minY) / rect.height * side)
    }

    /// Nil when MapKit can't make it, such as offline. The card shows the dots on the
    /// plain background then, and tries again the next time it appears.
    @concurrent
    private static func snapshot(_ rect: MKMapRect, side: CGFloat) async -> UIImage? {
        let options = MKMapSnapshotter.Options()
        options.mapRect = rect
        options.size = CGSize(width: side, height: side)
        options.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        // `MemoriesMapStyle.configuration()`, built here because this runs off the main actor.
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = configuration
        return try? await MKMapSnapshotter(options: options).start().image
    }
}
