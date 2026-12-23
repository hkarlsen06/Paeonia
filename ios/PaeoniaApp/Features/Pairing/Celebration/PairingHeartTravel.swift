import SwiftUI

/// Only the decorative heart crosses the encryption check. Its source can
/// disappear before the celebration has a layout, so keep its window frame.
@Observable
final class PairingHeartTravel {
    // Leave the avatars at rest, then spend most of the trip slowing down.
    // The invitation dissolves before the heart reaches the old headline.
    static let duration: TimeInterval = 0.76
    static let glide = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: 0.25, y: 0),
        endControlPoint: UnitPoint(x: 0.38, y: 1)
    )
    static let dissolve = Animation.easeInOut(duration: PaeoniaMotion.motionMorph)

    struct Trip: Identifiable {
        let id = UUID()
        var origin: CGRect

        func start(in frame: CGRect) -> CGPoint {
            CGPoint(x: origin.midX - frame.minX, y: origin.midY - frame.minY)
        }
    }

    struct Landing {
        let center: CGPoint
        let scale: CGFloat

        init(field: CGRect) {
            let projection = PairingCelebrationParticleProjection(size: field.size)
            center = CGPoint(x: field.minX + projection.center.x, y: field.minY + projection.center.y)
            scale = projection.initialHeartScale
        }
    }

    @ObservationIgnored var source: CGRect = .zero {
        didSet {
            // The joiner can scroll or rotate before the reply comes back.
            if trip != nil, !source.isEmpty { trip?.origin = source }
        }
    }
    @ObservationIgnored var isVisible = false
    private(set) var trip: Trip?

    func lift(reduceMotion: Bool) -> UUID? {
        guard !reduceMotion, isVisible, !source.isEmpty, trip == nil else { return nil }
        trip = Trip(origin: source)
        return trip?.id
    }

    func finish(_ id: UUID?) {
        if let id, trip?.id == id { trip = nil }
    }

    func cancel() { trip = nil }
}

/// Both the pending check and the celebration report their particle field.
struct PairingHeartTarget: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

extension View {
    func pairingHeartTravel(_ travel: PairingHeartTravel) -> some View {
        environment(travel)
            .background {
                // Both screens are translucent during the dissolve. Keep the
                // plum underneath them so the whole window never dips to black.
                if travel.trip != nil { Color.paeoniaBackgroundPrimary.ignoresSafeArea() }
            }
            .overlayPreferenceValue(PairingHeartTarget.self) { target in
                if let trip = travel.trip {
                    TravelingHeart(trip: trip, target: target) { travel.finish(trip.id) }
                        .id(trip.id)
                        .transition(.identity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onDisappear { travel.cancel() }
    }
}

private struct TravelingHeart: View {
    let trip: PairingHeartTravel.Trip
    let target: Anchor<CGRect>?
    let finish: () -> Void
    @State private var landing: PairingHeartTravel.Landing?

    var body: some View {
        GeometryReader { proxy in
            let start = trip.start(in: proxy.frame(in: .global))
            heart(scale: landing?.scale)
                .position(landing?.center ?? start)
                .onChange(of: target.map { proxy[$0] }, initial: true) { _, frame in
                    guard let frame, !frame.isEmpty else { return }
                    let destination = PairingHeartTravel.Landing(field: frame)
                    if landing != nil {
                        landing = destination
                        return
                    }
                    let move = Animation.timingCurve(PairingHeartTravel.glide, duration: PairingHeartTravel.duration)
                    withAnimation(move, completionCriteria: .removed) {
                        landing = destination
                    } completion: {
                        finish()
                    }
                }
        }
    }

    /// Keep the two textures on the same silhouette as the gloss turns to light.
    private func heart(scale: CGFloat?) -> some View {
        let width = trip.origin.width
        let startScale = width / PairingCelebrationTiming.heartSize
        return ZStack {
            PairingPhotoHeart(size: width)
                .scaleEffect((scale ?? startScale) / startScale)
                .opacity(scale == nil ? 1 : 0)
            PairingCelebrationHeartCore()
                // The blend below would otherwise add the glow to the fill it lies behind, and
                // the heart would darken in one frame when it lands.
                .compositingGroup()
                .scaleEffect(scale ?? startScale)
                .opacity(scale == nil ? 0 : 1)
                // Add the complementary opacities inside the heart alone,
                // keeping the fill solid halfway through the crossfade.
                .blendMode(.plusLighter)
        }
        .compositingGroup()
    }
}
