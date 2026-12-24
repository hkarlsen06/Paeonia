import Foundation

/// What the operator's status says (`SignedAppStatus`). `{}` means open. A field that does not parse
/// counts as absent, so one bad key cannot lock people out or hide the other switch.
nonisolated struct AppStatus: Decodable, Equatable, Sendable {
    struct Maintenance: Decodable, Equatable, Sendable {
        let en: String?
        let nb: String?
        /// When the notice ends, in seconds since 1970 (`SignedAppStatus.status(at:)`).
        let until: TimeInterval?

        /// The operator's text in the person's language, or the other language when only one is written.
        func message(prefersNorwegian: Bool) -> String {
            let texts = prefersNorwegian ? [nb, en] : [en, nb]
            return texts.lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""
        }
    }

    let minimumBuild: AppBuild?
    let maintenance: Maintenance?

    init(minimumBuild: AppBuild?, maintenance: Maintenance?) {
        self.minimumBuild = minimumBuild
        self.maintenance = maintenance
    }

    private enum CodingKeys: String, CodingKey {
        case minimumBuild = "minimum_build"
        case maintenance
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        minimumBuild = (try? container.decodeIfPresent(String.self, forKey: .minimumBuild)).flatMap(AppBuild.init)
        maintenance = (try? container.decodeIfPresent(Maintenance.self, forKey: .maintenance))
    }
}
