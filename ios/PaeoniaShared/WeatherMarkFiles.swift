import Foundation

/// Apple's Weather mark for the widgets. WeatherKit's attribution names it only as a web address,
/// which a widget cannot download in time to draw, so the app saves it here (`WeatherMarkStore`).
/// It is the white version, because every Paeonia widget has a dark background and the Lock Screen
/// draws only the image's shape.
nonisolated enum WeatherMarkFiles {
    static let appGroupIdentifier = "group.no.paeonia.app"
    static let path = "Widget/weather-mark.png"
    /// Apple may change the mark, so the app downloads it again after a week.
    static let maxAge: TimeInterval = 7 * 24 * 60 * 60

    static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)?
            .appending(path: path)
    }
}
