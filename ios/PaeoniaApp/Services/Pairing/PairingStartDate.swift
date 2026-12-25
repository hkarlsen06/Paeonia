import Foundation

enum PairingStartDateError: Error, Equatable {
    case invalidFormat
}

package nonisolated struct PairingStartDate: Equatable, Sendable {
    package let rawValue: String

    package init(rawValue: String) throws {
        let parts = rawValue.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4,
              parts[1].count == 2,
              parts[2].count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...12).contains(month),
              (1...31).contains(day)
        else {
            throw PairingStartDateError.invalidFormat
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone

        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        components.year = year
        components.month = month
        components.day = day

        guard let date = calendar.date(from: components) else {
            throw PairingStartDateError.invalidFormat
        }

        let resolvedComponents = calendar.dateComponents([.year, .month, .day], from: date)
        guard resolvedComponents.year == year,
              resolvedComponents.month == month,
              resolvedComponents.day == day
        else {
            throw PairingStartDateError.invalidFormat
        }

        self.rawValue = rawValue
    }

    package init(date: Date, calendar: Calendar = .current) {
        // `couples.started_on` is a PostgreSQL `date` encoded as Gregorian ISO.
        // A user's preferred display calendar may be Buddhist, Islamic, Hebrew,
        // etc.; extracting that calendar's year into an ISO string would persist
        // a completely different day. Keep the device time zone, but always use
        // Gregorian components at the storage boundary.
        let storageCalendar = Self.gregorianCalendar(in: calendar.timeZone)
        let components = storageCalendar.dateComponents([.year, .month, .day], from: date)
        self.rawValue = String(
            format: "%04d-%02d-%02d",
            components.year ?? 1,
            components.month ?? 1,
            components.day ?? 1
        )
    }

    package func date(calendar: Calendar = .current) -> Date? {
        let parts = rawValue.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2])
        else {
            return nil
        }

        let storageCalendar = Self.gregorianCalendar(in: calendar.timeZone)
        return storageCalendar.date(
            from: DateComponents(
                calendar: storageCalendar,
                timeZone: storageCalendar.timeZone,
                year: year,
                month: month,
                day: day
            )
        )
    }

    private static func gregorianCalendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}
