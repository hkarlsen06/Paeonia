import CoreLocation
import SwiftUI

/// "306 km" on one line in the middle of Home's bar, after the arrow that points to the partner.
/// The bar shows it only while the couple is apart (`HomeMapCouple.isTogether`). How old the
/// partner's place is shows in the sheet about them (`PartnerStatusSheet`).
struct HomeMapDistanceLine: View {
    let current: LocationPoint
    let partner: LocationPoint
    let partnerCoordinate: CLLocationCoordinate2D
    let partnerWasStaleAtLastRefresh: Bool
    let partnerName: String
    let compass: PartnerCompass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var rotation: Double?
    @State private var alignment = PartnerCompassAlignment()

    var body: some View {
        // VoiceOver hears how old the partner's place is, which changes with the clock.
        TimelineView(.everyMinute) { context in
            line(at: context.date)
                .task(id: scenePhase == .active) {
                    if scenePhase == .active { compass.start() } else { compass.stop() }
                }
        }
        .onChange(of: direction, initial: true) { _, direction in
            if alignment.linesUp(direction: direction) { PaeoniaHaptics.compassFoundPartner() }
            let previous = rotation
            var transaction = Transaction()
            // The first reliable reading appears in place, without turning from an invented north.
            transaction.disablesAnimations = previous == nil || direction == nil
            withTransaction(transaction) {
                rotation = direction.map { PartnerCompassDirection.rotation(angle: $0, previous: previous) }
            }
        }
        .onDisappear { compass.stop() }
    }

    private func line(at date: Date) -> some View {
        let meters = CoupleMapSnapshot.distanceMeters(current.coordinate, partnerCoordinate)
        let distance = CoupleMapSnapshot.formattedDistance(from: current.coordinate, to: partnerCoordinate)
        return HStack(spacing: PaeoniaSpacing.space4) {
            // The arrow points up until the first compass reading.
            Image(systemName: "location.north.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.paeoniaAccentPrimary)
                .rotationEffect(.degrees(rotation ?? 0))
                .animation(reduceMotion ? nil : PaeoniaMotion.buttonPress, value: rotation)
                .accessibilityHidden(true)
            // Rolls up when the partner moves away and down when they come closer.
            Text(distance)
                .contentTransition(.numericText(value: meters))
        }
        // The distance changes on its own as either phone moves.
        .animation(reduceMotion ? nil : PaeoniaMotion.countRoll, value: distance)
        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
        .fixedSize(horizontal: false, vertical: true)
        .font(PaeoniaTypography.bodyEmphasis)
        .foregroundStyle(.paeoniaTextPrimary)
        // One sentence, the same as the map card's, instead of "306 km" and "3 min" read apart.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.homeMapDistanceAccessibility(distance)))
        .accessibilityValue(Text(PartnerLocationRecordedStatus.accessibilityText(
            partnerName: partnerName,
            capturedAt: partner.capturedAt,
            wasStaleAtLastRefresh: partnerWasStaleAtLastRefresh,
            now: date
        )))
        .accessibilityIdentifier("home.map.distance")
    }

    private var direction: Double? {
        guard let heading = compass.heading, let origin = compass.coordinate,
              let bearing = PartnerCompassDirection.bearing(from: origin, to: partnerCoordinate) else { return nil }
        return bearing - heading
    }
}
