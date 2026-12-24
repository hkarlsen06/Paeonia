import Foundation

/// How often a countdown comes back. A countdown without one happens once.
package nonisolated enum CountdownRepeat: String, Codable, CaseIterable, Sendable {
    case weekly
    case monthly
    case yearly
}

/// The rule for dates that repeat: countdowns, birthdays (every year) and the anniversary.
/// `backend/convex/lib/coupleDates.ts` has the same rule. A change here needs the same change there.
nonisolated extension LockScreenCalendarDate {
    /// Occurrence `index` of this day when it repeats. A month or a year later keeps the day,
    /// or cuts it to the last day of a shorter month. Each occurrence is counted from this day,
    /// so 31 January every month falls on 28 February and then 31 March again.
    package func occurrence(_ index: Int, repeating repeats: CountdownRepeat) -> Self {
        switch repeats {
        case .weekly: Self(dayNumber: dayNumber + 7 * index)
        case .monthly: adding(months: index)
        case .yearly: adding(months: 12 * index)
        }
    }

    /// The first occurrence on or after `today`, and how many weeks, months or years after
    /// this day it is. A day still ahead is its own first occurrence, index 0.
    package func nextOccurrence(repeating repeats: CountdownRepeat, onOrAfter today: Self) -> (date: Self, index: Int) {
        guard self < today else { return (self, 0) }
        // The occurrence that falls in today's week, month or year. When it has passed, the one after it is next.
        let index = switch repeats {
        case .weekly: days(until: today) / 7
        case .monthly: (today.year - year) * 12 + today.month - month
        case .yearly: today.year - year
        }
        let candidate = occurrence(index, repeating: repeats)
        return candidate >= today ? (candidate, index) : (occurrence(index + 1, repeating: repeats), index + 1)
    }

    private func adding(months: Int) -> Self {
        let monthIndex = year * 12 + (month - 1) + months
        let year = monthIndex / 12
        let month = monthIndex % 12 + 1
        return Self(year: year, month: month, day: min(day, Self.daysIn(month: month, year: year)))
    }

    /// The day `dayNumber` days after 1970-01-01, the inverse of `dayNumber`.
    private init(dayNumber: Int) {
        let shifted = dayNumber + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        self.init(
            year: yearOfEra + era * 400 + (month <= 2 ? 1 : 0),
            month: month,
            day: dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        )
    }

    private static func daysIn(month: Int, year: Int) -> Int {
        switch month {
        case 2: isLeap(year) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    private static func isLeap(_ year: Int) -> Bool {
        year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    }
}
