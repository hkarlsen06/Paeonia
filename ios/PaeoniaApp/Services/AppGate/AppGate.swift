import Foundation

/// Whether the operator lets this build into the app.
nonisolated enum AppGate: Equatable, Sendable {
    case open
    case update
    case maintenance(message: String)

    /// Maintenance wins, because a new build cannot help while the app is paused. A build whose
    /// own version cannot be read is never asked to update.
    init(status: AppStatus, build: AppBuild?, prefersNorwegian: Bool) {
        if let maintenance = status.maintenance {
            self = .maintenance(message: maintenance.message(prefersNorwegian: prefersNorwegian))
        } else if let minimum = status.minimumBuild, let build, build < minimum {
            self = .update
        } else {
            self = .open
        }
    }

    /// Follows the language the app itself shows, as the rest of the app decides en versus nb.
    static var prefersNorwegian: Bool {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        return language.hasPrefix("nb") || language.hasPrefix("no")
    }
}
