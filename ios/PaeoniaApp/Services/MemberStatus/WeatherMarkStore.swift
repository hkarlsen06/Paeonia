import Foundation
import UIKit
import WeatherKit

/// The card, sheet and widgets all use Apple's white Weather mark on a dark background.
enum WeatherMarkStore {
    static func mark(for source: WeatherAttribution, saveForWidgets: Bool, now: Date = .now) async -> UIImage? {
        let local = saveForWidgets ? WeatherMarkFiles.url : nil
        if let local, isFresh(local, now: now), let mark = UIImage(contentsOfFile: local.path) {
            return mark
        }
        guard let (data, response) = try? await URLSession.paeonia.data(from: source.combinedMarkDarkURL),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let mark = UIImage(data: data)
        else { return nil }
        if let local {
            try? FileManager.default.createDirectory(
                at: local.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try? data.write(to: local, options: .atomic)
        }
        return mark
    }

    private static func isFresh(_ url: URL, now: Date) -> Bool {
        guard let saved = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
            return false
        }
        return now.timeIntervalSince(saved) < WeatherMarkFiles.maxAge
    }
}
