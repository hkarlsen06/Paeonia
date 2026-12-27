import Foundation
import ImageIO

/// The day a new memory starts on: the day its photos were taken. Reads the date from each
/// photo's own metadata, before upload. The date itself is not sent, and the upload re-encodes the
/// photo without its metadata.
nonisolated enum PhotoDay {
    /// The day most of the photos are from, and the earliest of them when several share the
    /// lead. A day after `today` comes from a wrong clock or a time zone ahead, and is left out.
    static func defaultDay(of days: [String], today: String) -> String? {
        let counts = Dictionary(grouping: days.filter { $0 <= today }) { $0 }.mapValues(\.count)
        guard let most = counts.values.max() else { return nil }
        return counts.filter { $0.value == most }.keys.min()
    }

    /// The `yyyy-MM-dd` each photo was taken on. Photos without a date are left out.
    @concurrent
    static func days(in photos: [Data]) async -> [String] {
        photos.compactMap(day(in:))
    }

    static func day(in data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        else { return nil }
        let taken = exif[kCGImagePropertyExifDateTimeOriginal] ?? exif[kCGImagePropertyExifDateTimeDigitized]
        return (taken as? String).flatMap(day(fromTimestamp:))
    }

    /// EXIF writes "2026:12:26 23:40:00" by the clock where the photo was taken, so the day is
    /// read as written and never moved to this phone's time zone. A camera without a set clock
    /// writes zeros.
    static func day(fromTimestamp timestamp: String) -> String? {
        let day = String(timestamp.prefix(10).replacing(":", with: "-"))
        guard let date = MemoryTimeline.parseLocalDate(day),
              MemoryTimeline.localDateString(for: date, timeZone: .gmt) == day
        else { return nil }
        return day
    }
}
