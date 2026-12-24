import Foundation

/// Text the inviter typed for a first day question but has not sent yet, by question
/// version. After pairing, the daily answer screen takes it for the question that
/// version became (`DailyChallengeViewModel.adoptFirstDayDrafts`). It belongs to no
/// couple, so an ended relationship's purge keeps it and only sign-out clears it.
final class UserDefaultsFirstDayAnswerDraftStore {
    static let shared = UserDefaultsFirstDayAnswerDraftStore()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func key(for userID: UUID) -> String {
        "paeonia.firstDay.answerDrafts.\(userID.uuidString)"
    }

    func texts(for userID: UUID) -> [UUID: String] {
        (try? load(for: userID)) ?? [:]
    }

    private func load(for userID: UUID) throws -> [UUID: String] {
        guard let data = try defaults.privateData(forKey: key(for: userID)) else { return [:] }
        let stored = try JSONDecoder().decode([String: String].self, from: data)
        return stored.reduce(into: [:]) { result, entry in
            if let versionID = UUID(uuidString: entry.key) {
                result[versionID] = entry.value
            }
        }
    }

    /// Blank text removes the entry.
    func setText(_ text: String, for questionVersionID: UUID, userID: UUID) {
        guard var current = try? load(for: userID) else { return }
        let hasContent = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        current[questionVersionID] = hasContent ? text : nil
        persist(current, for: userID)
    }

    func clearText(for questionVersionID: UUID, userID: UUID) {
        guard var current = try? load(for: userID) else { return }
        current[questionVersionID] = nil
        persist(current, for: userID)
    }

    func clearAll(for userID: UUID) {
        defaults.removeObject(forKey: key(for: userID))
    }

    private func persist(_ texts: [UUID: String], for userID: UUID) {
        guard !texts.isEmpty else {
            defaults.removeObject(forKey: key(for: userID))
            return
        }
        let values = Dictionary(uniqueKeysWithValues: texts.map { ($0.key.uuidString, $0.value) })
        try? defaults.setPrivateData(JSONEncoder().encode(values), forKey: key(for: userID))
    }

    // MARK: Saved answers this phone has replaced

    private struct Saved: Codable {
        var latest: UUID
        var replaced: Set<UUID> = []
    }

    private func savedKey(for userID: UUID) -> String {
        "paeonia.firstDay.savedRevisions.\(userID.uuidString)"
    }

    private func saved(for userID: UUID) -> Saved? {
        guard let data = try? defaults.privateData(forKey: savedKey(for: userID)) else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }

    /// Call once the server has taken a save. The save before it on this phone counts as
    /// replaced from then on, so the service cannot hand that one to the partner instead.
    func noteSaved(revision: UUID, userID: UUID) {
        var record = saved(for: userID) ?? Saved(latest: revision)
        if record.latest != revision {
            record.replaced.insert(record.latest)
            record.latest = revision
        }
        record.replaced.remove(revision)
        try? defaults.setPrivateData(JSONEncoder().encode(record), forKey: savedKey(for: userID))
    }

    /// Saves this phone knows it replaced. A save from another phone is not in it.
    func replacedRevisions(for userID: UUID) -> Set<UUID> {
        saved(for: userID)?.replaced ?? []
    }

    /// Sign-out only. `clearAll` runs when a daily screen adopts the typed text, which can be
    /// before the saved answer has reached the partner.
    func forgetSaved(for userID: UUID) {
        defaults.removeObject(forKey: savedKey(for: userID))
    }

    /// Returns the text and removes it, so it is used once.
    func takeText(for questionVersionID: UUID, userID: UUID) -> String? {
        guard let text = texts(for: userID)[questionVersionID] else {
            return nil
        }
        clearText(for: questionVersionID, userID: userID)
        return text
    }
}
