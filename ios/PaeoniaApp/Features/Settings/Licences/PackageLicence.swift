import Foundation

/// One open source package Paeonia uses and its licence, from the bundled
/// `PackageLicences.txt`, or code Paeonia carries from one, from `IncludedCodeLicences.txt`.
/// `ios/Scripts/collect-package-licences.py` writes the first from `Package.resolved` and
/// describes the format. The second is kept by hand in the same format.
nonisolated struct PackageLicence: Identifiable, Equatable, Sendable {
    /// The package's name and version, such as "Kingfisher 8.16.0".
    let name: String
    /// Where the package comes from.
    let source: String
    let text: String

    var id: String { name }

    /// The bundled packages and carried code, by name.
    static func bundled(in bundle: Bundle = .main) -> [PackageLicence] {
        ["PackageLicences", "IncludedCodeLicences", "PairingLicences"]
            .compactMap { bundle.url(forResource: $0, withExtension: "txt") }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .flatMap(parse)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// A form feed on its own line separates the packages. Each starts with its
    /// name, then its source, then a blank line and the licence.
    static func parse(_ file: String) -> [PackageLicence] {
        file.components(separatedBy: "\n\u{0C}\n").compactMap { entry in
            let parts = entry.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else {
                return nil
            }
            return PackageLicence(
                name: String(parts[0]),
                source: String(parts[1]),
                text: parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }
}
