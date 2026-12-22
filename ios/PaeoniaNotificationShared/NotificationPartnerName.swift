import Foundation

/// The server holds no readable name, so a push says "your partner" or "partneren din". The open
/// app and, for someone who turned it on, the notification extension put the partner's name there.
/// The name never leaves the phone.
nonisolated enum NotificationPartnerName {
    /// The server sets this on a push that mentions the partner, for a person with the setting on.
    static let payloadKey = "names_partner"

    /// The name's file in the App Group. It exists only while the setting is on.
    static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.no.paeonia.app")?
            .appending(path: "Notifications/partner-name")
    }

    static func read(from file: URL?) -> String? {
        guard let file, let data = try? Data(contentsOf: file) else { return nil }
        let name = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }

    /// `text` with `name` in place of the server's words for the partner.
    static func naming(_ text: String, with name: String) -> String {
        // At the start of a sentence or inside one.
        text.replacing(#/\b(?:[Yy]our partner|[Pp]artneren din)\b/#, with: name)
    }
}
