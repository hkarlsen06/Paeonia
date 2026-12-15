import Foundation

protocol PairingInviteStoring: AnyObject {
    func loadInvite(for userID: String) -> PairingInvite?
    func saveInvite(_ invite: PairingInvite, for userID: String)
    func clearInvite(for userID: String)
}

final class UserDefaultsPairingInviteStore: PairingInviteStoring {
    static let shared = UserDefaultsPairingInviteStore()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadInvite(for userID: String) -> PairingInvite? {
        guard let data = try? defaults.privateData(forKey: key(for: userID)) else { return nil }
        guard let storedInvite = try? JSONDecoder().decode(StoredPairingInvite.self, from: data),
              storedInvite.expiresAt > Date()
        else {
            clearInvite(for: userID)
            return nil
        }

        return storedInvite.invite
    }

    func saveInvite(_ invite: PairingInvite, for userID: String) {
        let storedInvite = StoredPairingInvite(invite: invite)
        guard let data = try? JSONEncoder().encode(storedInvite) else {
            return
        }

        try? defaults.setPrivateData(data, forKey: key(for: userID))
    }

    func clearInvite(for userID: String) {
        let variants = [
            userID,
            UUID(uuidString: userID)?.uuidString,
            UUID(uuidString: userID)?.uuidString.lowercased(),
        ]
        // Removing a missing key still tells every `@AppStorage` view that defaults changed,
        // and `loadInvite` clears on every read that finds no invite.
        for variant in Set(variants.compactMap { $0 }) where defaults.object(forKey: key(for: variant)) != nil {
            defaults.removeObject(forKey: key(for: variant))
        }
    }

    private func key(for userID: String) -> String {
        "paeonia.pairing.invite.\(userID)"
    }
}

private struct StoredPairingInvite: Codable {
    let id: UUID
    let code: String
    let joinURL: URL
    let expiresAt: Date

    init(invite: PairingInvite) {
        self.id = invite.id
        self.code = invite.code
        self.joinURL = invite.joinURL
        self.expiresAt = invite.expiresAt
    }

    var invite: PairingInvite {
        PairingInvite(
            id: id,
            code: code,
            joinURL: joinURL,
            expiresAt: expiresAt
        )
    }
}
