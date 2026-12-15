import Foundation

nonisolated extension PaeoniaConvexClient {
    /// Formats a Date as UTC ISO-8601 with milliseconds (`YYYY-MM-DDTHH:MM:SS.sssZ`) without
    /// allocating `Date.ISO8601FormatStyle` or touching ICU on every timestamp.
    static func formatISO8601(_ date: Date) -> String {
        FastUTCISO8601.format(date)
    }

    /// Zero-allocation fast parser for UTC RFC3339 timestamps (`YYYY-MM-DDTHH:MM:SS(.f+)Z`),
    /// falling back to `Date.ISO8601FormatStyle` for non-UTC offsets or unusual formats.
    static func parseISO8601(_ string: String) -> Date? {
        FastUTCISO8601.parse(string)
    }
}

private nonisolated enum FastUTCISO8601 {
    private static let fallbackFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let fallbackWhole = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    private struct CivilDate {
        let year: Int
        let month: Int
        let day: Int
    }

    static func format(_ date: Date) -> String {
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
        let civil = civilFromDays(days)
        guard civil.year >= 0, civil.year <= 9_999 else {
            return Date(timeIntervalSince1970: (Double(totalMillis) + 0.5) / 1_000)
                .formatted(fallbackFractional)
        }
        return encode(civil: civil, daySeconds: daySeconds, millis: millis)
    }

    static func parse(_ string: String) -> Date? {
        if let fast = parseFastUTC(string) {
            return fast
        }
        if let date = try? Date(string, strategy: fallbackFractional) {
            return date
        }
        return try? Date(string, strategy: fallbackWhole)
    }

    /// Howard Hinnant's civil-from-days algorithm (exact proleptic Gregorian calendar).
    private static func civilFromDays(_ days: Int64) -> CivilDate {
        let shifted = days + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let doe = Int(shifted - era * 146_097)
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
        let baseYear = yoe + Int(era) * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        return CivilDate(year: baseYear + (month <= 2 ? 1 : 0), month: month, day: day)
    }

    /// Howard Hinnant's days-from-civil algorithm.
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int64 {
        let adjYear = year - (month <= 2 ? 1 : 0)
        let era = (adjYear >= 0 ? adjYear : adjYear - 399) / 400
        let yoe = adjYear - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return Int64(era) * 146_097 + Int64(doe) - 719_468
    }

    private static func encode(civil: CivilDate, daySeconds: Int, millis: Int) -> String {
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
              isValidDateTime(
                  CivilDate(year: year, month: month, day: day), hour: hour, minute: minute, second: second
              ),
              let fracSeconds = parseFractionalSeconds(bytes, count: count)
        else { return nil }
        let days = daysFromCivil(year: year, month: month, day: day)
        let wholeSeconds = days * 86_400 + Int64(hour * 3_600 + minute * 60 + second)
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

    private static func isValidDateTime(_ civil: CivilDate, hour: Int, minute: Int, second: Int) -> Bool {
        guard civil.month >= 1, civil.month <= 12, civil.day >= 1, hour <= 23, minute <= 59, second <= 59 else {
            return false
        }
        let maxDay: Int
        switch civil.month {
        case 2:
            let year = civil.year
            maxDay = ((year % 4 == 0 && year % 100 != 0) || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11:
            maxDay = 30
        default:
            maxDay = 31
        }
        return civil.day <= maxDay
    }
}
