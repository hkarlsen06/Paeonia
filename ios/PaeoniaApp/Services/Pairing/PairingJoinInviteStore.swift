import Foundation

/// The partner's code saved by someone who joins their partner. While one is saved, the
/// join screen takes the place of the paywall and the invite screen.
nonisolated struct PendingJoinInvite: Equatable, Sendable {
    /// Normalized.
    let code: String
    /// A local Keychain reference. The private link stays out of preferences.
    let reference: UUID?
    /// The server turned the code down. The person still joins their partner, so the join
    /// screen asks for a new code, and this one is never checked again.
    private(set) var refusal: PairingCodeRefusal?

    /// Nil for text that is not a code.
    init?(code: String, reference: UUID? = nil) {
        guard let normalized = try? PairingInviteCode.normalized(code) else {
            return nil
        }
        self.code = normalized
        self.reference = reference
    }

    @MainActor
    static func capturing(
        _ url: URL, capture: @MainActor (URL) throws -> UUID? = PrivatePairingInvites.capture
    ) -> Self? {
        guard let code = PairingJoinURL.inviteCode(from: url) else { return nil }
        guard url.fragment() != nil else { return Self(code: code) }
        guard let reference = try? capture(url) else { return nil }
        return Self(code: code, reference: reference)
    }

    /// Only the exact private link shown by the other phone can arrive through a scan.
    @MainActor
    static func scanned(
        _ text: String, capture: @MainActor (URL) throws -> UUID? = PrivatePairingInvites.capture
    ) -> Self? {
        guard let url = URL(string: text, encodingInvalidCharacters: false),
              url.absoluteString.utf8.elementsEqual(text.utf8), url.fragment() != nil,
              let invite = capturing(url, capture: capture), invite.reference != nil else { return nil }
        return invite
    }

    @MainActor
    static func typed(_ normalized: String) throws -> Self {
        let entry = try TypedInvitation.Code(normalized)
        let reference = try PrivatePairingInvites.capture(entry)
        guard let pending = Self(code: entry.locator, reference: reference) else {
            throw PairingInviteCodeError.invalidCharacters
        }
        return pending
    }

    /// Nil means ordinary text. A broken or unavailable invite needs an explanation.
    @MainActor
    static func pasted(in text: String) throws -> Self? {
        guard let link = try PairingInviteCode.pastedLink(in: text) else { return nil }
        guard let invite = capturing(link) else { throw PairingInviteCodeError.invalidJoinURL }
        return invite
    }

    @MainActor
    func discard() {
        if let reference { PrivatePairingInvites.discard(reference) }
    }

    func refused(_ refusal: PairingCodeRefusal) -> PendingJoinInvite {
        var refused = self
        refused.refusal = refusal
        return refused
    }
}

/// A URL can arrive before the root is mounted or the account is known.
/// Only a successfully captured invitation may replace a saved one.
struct PairingInviteDelivery {
    enum Feedback {
        case alreadyPaired
        case enterCode
        case received
    }

    var pending: PendingJoinInvite? {
        didSet {
            // Multiple URLs can arrive in one frame, before preferences
            // observe the first one. Drop its inbox item even in that case.
            if oldValue?.reference != pending?.reference { oldValue?.discard() }
        }
    }
    private var opened: Bool?

    init(pending: PendingJoinInvite? = nil) {
        self.pending = pending
    }

    mutating func open(
        _ url: URL, capture: @MainActor (URL) throws -> UUID? = PrivatePairingInvites.capture
    ) -> Bool {
        guard PairingJoinURL.recognizes(url) else { return false }
        let invite = PendingJoinInvite.capturing(url, capture: capture)
        if let invite { pending = invite }
        opened = invite != nil
        return true
    }

    func feedback(for state: AppState) -> Feedback? {
        guard let opened, state != .launching else { return nil }
        if state == .paired || state == .pairedPaywalled { return .alreadyPaired }
        return opened ? .received : .enterCode
    }

    mutating func acknowledge() { opened = nil }
}

final class UserDefaultsPairingJoinInviteStore {
    static let shared = UserDefaultsPairingJoinInviteStore()

    /// A saved code can be no older than the invite it came from, so an older one cannot
    /// work anymore.
    nonisolated static let maximumAge = TimeInterval(PairingInviteCode.lifetimeDays) * 24 * 60 * 60

    private let defaults: UserDefaults
    private let now: () -> Date
    private let key = "paeonia.pairing.pendingJoinInviteCode"
    private let savedAtKey = "paeonia.pairing.pendingJoinInviteCodeSavedAt"
    private let refusalKey = "paeonia.pairing.pendingJoinInviteRefusal"

    private struct SavedLink: Codable {
        let code: String
        let reference: UUID
    }

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
    }

    /// A refused code is kept whatever its age, because it is never checked again and
    /// only says the person is joining.
    func loadInvite() -> PendingJoinInvite? {
        guard let invite = storedInvite() else { return nil }

        if let refusal = defaults.string(forKey: refusalKey).flatMap(PairingCodeRefusal.init(rawValue:)) {
            return invite.refused(refusal)
        }

        guard let savedAt = defaults.object(forKey: savedAtKey) as? Date,
              now().timeIntervalSince(savedAt) <= Self.maximumAge
        else {
            clearInvite()
            return nil
        }

        return invite
    }

    func saveInvite(_ invite: PendingJoinInvite) {
        let previous = storedInvite()
        let reference = invite.refusal == nil ? invite.reference : nil
        if previous?.code != invite.code || previous?.reference != reference {
            do {
                let record = try reference.map { try JSONEncoder().encode(SavedLink(code: invite.code, reference: $0)) }
                try defaults.setPrivateData(record ?? Data(invite.code.utf8), forKey: key)
            } catch {
                return
            }
            if previous?.reference != reference { previous?.discard() }
            defaults.set(now(), forKey: savedAtKey)
        }
        defaults.set(invite.refusal?.rawValue, forKey: refusalKey)
    }

    private func storedInvite() -> PendingJoinInvite? {
        guard let bytes = try? defaults.privateData(forKey: key) else { return nil }
        if let link = try? JSONDecoder().decode(SavedLink.self, from: bytes) {
            return PendingJoinInvite(code: link.code, reference: link.reference)
        }
        guard let code = String(bytes: bytes, encoding: .utf8) else { return nil }
        return PendingJoinInvite(code: code)
    }

    func clearInvite() {
        storedInvite()?.discard()
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: savedAtKey)
        defaults.removeObject(forKey: refusalKey)
    }
}
