import Foundation
import UIKit
import WeatherKit

/// Saves Apple's Weather mark from WeatherKit's attribution for the widgets (`WeatherMarkFiles`).
/// Until it is saved, the widgets draw the mark themselves.
enum WeatherMarkStore {
    /// Downloads the mark unless a copy from the last week is there. A failure keeps the old copy,
    /// and the next launch that shows the partner's weather tries again.
    static func refreshIfNeeded(now: Date = .now) async {
        guard let local = WeatherMarkFiles.url,
              !isFresh(local, now: now),
              let attribution = try? await WeatherService.shared.attribution,
              let (data, response) = try? await URLSession.paeonia.data(from: attribution.combinedMarkDarkURL),
              (response as? HTTPURLResponse)?.statusCode == 200,
              UIImage(data: data) != nil
        else {
            return
        }
        try? FileManager.default.createDirectory(
            at: local.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: local, options: .atomic)
    }

    private static func isFresh(_ url: URL, now: Date) -> Bool {
        guard let saved = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
            return false
        }
        return now.timeIntervalSince(saved) < WeatherMarkFiles.maxAge
    }
}
