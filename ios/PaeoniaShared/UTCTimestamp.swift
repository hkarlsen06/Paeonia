import Foundation

/// Reads and writes the UTC timestamps the server uses, without a formatter for each one.
package nonisolated enum UTCTimestamp {
    private static let fallbackFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let fallbackWhole = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    package static func format(_ date: Date) -> String {
        let totalMillis = Int64((date.timeIntervalSince1970 * 1_000).rounded())
        var millis = Int(totalMillis % 1_000)
        var totalSeconds = totalMillis / 1_000
        if millis < 0 {
            millis += 1_000
            totalSeconds -= 1
        }
        var daySeconds = Int(totalSeconds % 86_400)
        var days = totalSeconds / 86_400
        if daySeconds < 0 {
            daySeconds += 86_400
            days -= 1
        }
        let civil = LockScreenCalendarDate(dayNumber: Int(days))
        guard civil.year >= 0, civil.year <= 9_999 else {
            return Date(timeIntervalSince1970: (Double(totalMillis) + 0.5) / 1_000)
                .formatted(fallbackFractional)
        }
        return encode(civil: civil, daySeconds: daySeconds, millis: millis)
    }

    package static func parse(_ string: String) -> Date? {
        if let fast = parseFastUTC(string) {
            return fast
        }
        if let date = try? Date(string, strategy: fallbackFractional) {
            return date
        }
        return try? Date(string, strategy: fallbackWhole)
    }

    private static func encode(civil: LockScreenCalendarDate, daySeconds: Int, millis: Int) -> String {
        let hour = daySeconds / 3_600
        let minute = (daySeconds % 3_600) / 60
        let second = daySeconds % 60
        var bytes = [UInt8](repeating: 0, count: 24)
        @inline(__always) func digit(_ val: Int) -> UInt8 { UInt8(48 + val) }
        bytes[0] = digit(civil.year / 1_000)
        bytes[1] = digit((civil.year / 100) % 10)
        bytes[2] = digit((civil.year / 10) % 10)
        bytes[3] = digit(civil.year % 10)
        bytes[4] = 45
        bytes[5] = digit(civil.month / 10)
        bytes[6] = digit(civil.month % 10)
        bytes[7] = 45
        bytes[8] = digit(civil.day / 10)
        bytes[9] = digit(civil.day % 10)
        bytes[10] = 84
        bytes[11] = digit(hour / 10)
        bytes[12] = digit(hour % 10)
        bytes[13] = 58
        bytes[14] = digit(minute / 10)
        bytes[15] = digit(minute % 10)
        bytes[16] = 58
        bytes[17] = digit(second / 10)
        bytes[18] = digit(second % 10)
        bytes[19] = 46
        bytes[20] = digit(millis / 100)
        bytes[21] = digit((millis / 10) % 10)
        bytes[22] = digit(millis % 10)
        bytes[23] = 90
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    private static func parseFastUTC(_ string: String) -> Date? {
        let count = string.utf8.count
        guard count >= 20, count <= 32 else { return nil }
        guard let parsed = string.utf8.withContiguousStorageIfAvailable({ bytes in
            parseBytes(bytes, count: count)
        }) else {
            return nil
        }
        return parsed
    }

    private static func parseBytes(_ bytes: UnsafeBufferPointer<UInt8>, count: Int) -> Date? {
        guard bytes[4] == 45, bytes[7] == 45,
              bytes[10] == 84 || bytes[10] == 116,
              bytes[13] == 58, bytes[16] == 58,
              bytes[count - 1] == 90 || bytes[count - 1] == 122
        else { return nil }
        guard let year = parseDigits(bytes, start: 0, length: 4),
              let month = parseDigits(bytes, start: 5, length: 2),
              let day = parseDigits(bytes, start: 8, length: 2),
              let hour = parseDigits(bytes, start: 11, length: 2),
              let minute = parseDigits(bytes, start: 14, length: 2),
              let second = parseDigits(bytes, start: 17, length: 2),
              let fracSeconds = parseFractionalSeconds(bytes, count: count)
        else { return nil }
        let civil = LockScreenCalendarDate(year: year, month: month, day: day)
        guard isValidDateTime(civil, hour: hour, minute: minute, second: second) else { return nil }
        let wholeSeconds = Int64(civil.dayNumber) * 86_400 + Int64(hour * 3_600 + minute * 60 + second)
        return Date(timeIntervalSince1970: Double(wholeSeconds) + fracSeconds)
    }

    @inline(__always)
    private static func parseDigits(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, length: Int) -> Int? {
        var result = 0
        for offset in 0..<length {
            let byte = bytes[start + offset]
            guard byte >= 48, byte <= 57 else { return nil }
            result = result * 10 + Int(byte - 48)
        }
        return result
    }

    private static func parseFractionalSeconds(_ bytes: UnsafeBufferPointer<UInt8>, count: Int) -> Double? {
        guard count > 20 else { return 0.0 }
        guard bytes[19] == 46, count > 21 else { return nil }
        var frac = 0.0
        var scale = 0.1
        for idx in 20..<(count - 1) {
            let byte = bytes[idx]
            guard byte >= 48, byte <= 57 else { return nil }
            frac += Double(byte - 48) * scale
            scale *= 0.1
        }
        return frac
    }

    private static func isValidDateTime(_ civil: LockScreenCalendarDate, hour: Int, minute: Int, second: Int) -> Bool {
        guard civil.month >= 1, civil.month <= 12, civil.day >= 1, hour <= 23, minute <= 59, second <= 59 else {
            return false
        }
        return civil.day <= LockScreenCalendarDate.daysIn(month: civil.month, year: civil.year)
    }
}
