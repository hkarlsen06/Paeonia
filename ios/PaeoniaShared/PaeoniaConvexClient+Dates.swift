import Foundation

nonisolated extension PaeoniaConvexClient {
    /// Formats a Date as UTC ISO-8601 with milliseconds (`YYYY-MM-DDTHH:MM:SS.sssZ`) without
    /// allocating `Date.ISO8601FormatStyle` or touching ICU on every timestamp.
    package static func formatISO8601(_ date: Date) -> String {
        UTCTimestamp.format(date)
    }

    /// Zero-allocation fast parser for UTC RFC3339 timestamps (`YYYY-MM-DDTHH:MM:SS(.f+)Z`),
    /// falling back to `Date.ISO8601FormatStyle` for non-UTC offsets or unusual formats.
    package static func parseISO8601(_ string: String) -> Date? {
        UTCTimestamp.parse(string)
    }
}
