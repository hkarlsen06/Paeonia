import Foundation

/// The partner's id and the name calls show for them, kept in the App Group's defaults. The app
/// writes it (`CallPartner`) and reads it on a locked phone, where its store is out of reach. The
/// Siri call handler (`PaeoniaSiriCalls`) reads it, because an extension cannot open the app's
/// store at all. The defaults stay readable after the first unlock.
nonisolated enum CallPartnerCache {
    nonisolated enum Slot: String {
        /// The partner as this phone last knew them.
        case partner = "paeonia.calls.partner"
        /// The partner as their last ring named them.
        case lastRing = "paeonia.calls.lastRing"
    }

    nonisolated struct Entry: Equatable, Sendable {
        let userID: UUID
        let name: String
    }

    private static let appGroupIdentifier = "group.no.paeonia.app"
    private static let userIDKey = "user_id"
    private static let nameKey = "name"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupIdentifier) ?? .standard
    }

    static func read(_ slot: Slot) -> Entry? {
        guard let stored = defaults.dictionary(forKey: slot.rawValue),
              let userID = (stored[userIDKey] as? String).flatMap(UUID.init(uuidString:)),
              let name = stored[nameKey] as? String
        else {
            return nil
        }
        return Entry(userID: userID, name: name)
    }

    static func write(_ entry: Entry, to slot: Slot) {
        defaults.set([userIDKey: entry.userID.uuidString, nameKey: entry.name], forKey: slot.rawValue)
    }

    static func clear() {
        defaults.removeObject(forKey: Slot.partner.rawValue)
        defaults.removeObject(forKey: Slot.lastRing.rawValue)
    }
}
