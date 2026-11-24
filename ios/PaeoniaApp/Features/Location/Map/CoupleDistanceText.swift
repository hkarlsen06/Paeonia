import CoreLocation
import Foundation

/// How far apart the partners are, as short as it reads well, because it shares the middle of
/// Home's bar with the streak. Whole metres, feet or yards under a kilometre or a tenth of a mile,
/// one decimal under 10 km or 10 mi, whole numbers above, and no thousands separator: "950 m",
/// "3,6 km", "1151 km", "390 ft", "0.6 mi", "6137 mi". The units follow the region, as Apple's
/// road distances do.
enum CoupleDistanceText {
    static func format(meters: CLLocationDistance, locale: Locale = .current) -> String {
        let units = Units(locale.measurementSystem)
        let distance = Measurement(value: meters, unit: UnitLength.meters)
        let inLong = distance.converted(to: units.long)
        let shown = if inLong.value >= units.longFrom {
            inLong
        } else {
            // Tens, so a phone's jitter doesn't flicker the last digit.
            Measurement(value: max(10, (distance.converted(to: units.short).value / 10).rounded() * 10),
                        unit: units.short)
        }
        let fraction = shown.unit == units.long && shown.value < 9.95 ? 0...1 : 0...0
        return shown.formatted(.measurement(
            width: .abbreviated,
            usage: .asProvided,
            numberFormatStyle: .number.precision(.fractionLength(fraction)).grouping(.never)
        ).locale(locale))
    }

    private struct Units {
        let long: UnitLength
        let short: UnitLength
        /// Where the long unit takes over: where the short one would round up to a tenth of it,
        /// or to a whole kilometre.
        let longFrom: Double

        init(_ system: Locale.MeasurementSystem) {
            switch system {
            case .us: (long, short, longFrom) = (.miles, .feet, 0.095)
            case .uk: (long, short, longFrom) = (.miles, .yards, 0.095)
            default: (long, short, longFrom) = (.kilometers, .meters, 0.995)
            }
        }
    }
}
