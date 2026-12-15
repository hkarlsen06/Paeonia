import Foundation
import Synchronization

/// Only an opaque id crosses the process boundary. The signed-in app keeps
/// local display names in memory. Siri never receives their cached names.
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

    /// Keep Siri's partner reference distinct from a contact name or a raw account id.
    static func intentHandle(for userID: UUID) -> String {
        "paeonia-partner-" + userID.uuidString.lowercased()
    }

    private static let appGroupIdentifier = "group.no.paeonia.app"
    private static let names = Mutex<[Slot: Entry]>([:])

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupIdentifier) ?? .standard
    }

    /// Discard the display names an earlier build stored alongside the ids.
    static func removeLegacyNames(in defaults: UserDefaults) {
        for slot in [Slot.partner, .lastRing] {
            guard let old = defaults.dictionary(forKey: slot.rawValue) else { continue }
            let userID = (old["user_id"] as? String).flatMap(UUID.init(uuidString:))
            defaults.set(userID?.uuidString, forKey: slot.rawValue)
        }
    }

    static func read(_ slot: Slot) -> Entry? {
        names.withLock { entries in
            guard let id = defaults.string(forKey: slot.rawValue).flatMap(UUID.init(uuidString:)) else {
                return nil
            }
            if let entry = entries[slot], entry.userID == id { return entry }
            return Entry(userID: id, name: "Paeonia")
        }
    }

    static func write(_ entry: Entry, to slot: Slot) {
        names.withLock { entries in
            defaults.set(entry.userID.uuidString, forKey: slot.rawValue)
            entries[slot] = entry
        }
    }

    static func clear() {
        names.withLock { entries in
            entries.removeAll()
            defaults.removeObject(forKey: Slot.partner.rawValue)
            defaults.removeObject(forKey: Slot.lastRing.rawValue)
        }
    }
}
