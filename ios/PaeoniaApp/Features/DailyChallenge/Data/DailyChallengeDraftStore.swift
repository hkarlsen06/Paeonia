import Foundation

/// Local persistence for half-written daily answers so a partly-finished reply isn't
/// lost when the answering screen is closed and reopened — or the app is relaunched.
/// Drafts are keyed per user so one person's in-progress answer never appears in
/// another's session on a shared device.
protocol DailyChallengeDraftStoring: AnyObject {
    func drafts(for userID: UUID) -> [UUID: DailyAnswerDraft]
    func setDraft(_ draft: DailyAnswerDraft, for instanceID: UUID, userID: UUID)
    func clearDraft(for instanceID: UUID, userID: UUID)
}

final class UserDefaultsDailyChallengeDraftStore: DailyChallengeDraftStoring {
    static let shared = UserDefaultsDailyChallengeDraftStore()

    /// Bump when `DailyAnswerDraft`'s stored shape changes in a way that needs
    /// migration. New optional fields decode as nil on old data and don't need it.
    private static let schemaVersion = 1

    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// One JSON blob of Codable drafts per user.
    private func key(for userID: UUID) -> String {
        "paeonia.dailyChallenge.drafts.v2.\(userID.uuidString)"
    }

    func drafts(for userID: UUID) -> [UUID: DailyAnswerDraft] {
        (try? load(for: userID)) ?? [:]
    }

    /// Distinguish an empty draft set from a protected record we cannot currently read.
    private func load(for userID: UUID) throws -> [UUID: DailyAnswerDraft] {
        guard let data = try defaults.privateData(forKey: key(for: userID)) else { return [:] }
        let envelope = try decoder.decode(DraftEnvelope.self, from: data)
        guard envelope.schemaVersion == Self.schemaVersion else { throw CocoaError(.fileReadCorruptFile) }
        let drafts = map(envelope.drafts)
        guard drafts.count == envelope.drafts.count else { throw CocoaError(.fileReadCorruptFile) }
        return drafts
    }

    func setDraft(_ draft: DailyAnswerDraft, for instanceID: UUID, userID: UUID) {
        guard var current = try? load(for: userID) else { return }
        if draft.hasContent {
            current[instanceID] = draft
        } else {
            current[instanceID] = nil
        }
        try? persist(current, for: userID)
    }

    func clearDraft(for instanceID: UUID, userID: UUID) {
        guard var current = try? load(for: userID) else { return }
        current[instanceID] = nil
        try? persist(current, for: userID)
    }

    func clearDrafts(for userID: UUID) {
        defaults.removeObject(forKey: key(for: userID))
    }

    /// A late response cannot replace an edit made while the original was sending.
    /// Return success only after the protected record and its attachment are readable.
    func keepReturnedAnswer(
        _ payload: DailySubmitAnswerOperationPayload, owner: UUID, mediaStore: any DailyAnswerMediaDraftStoring,
        token: LocalPrivacyWriteGuard.Token
    ) -> Bool {
        let instance = payload.instanceID
        let draft = payload.content.restoredDraft
        guard draft.hasContent, !Task.isCancelled else { return false }
        do {
            return try LocalPrivacyWriteGuard.shared.write(ownerUserID: owner, token: token) {
                var current = try load(for: owner)
                if let saved = current[instance], saved != draft { return false }
                if let media = payload.media {
                    guard try ensureStaged(media, for: instance, in: mediaStore) else { return false }
                }
                if current[instance] == draft { return true }
                current[instance] = draft
                try persist(current, for: owner)
                return try load(for: owner) == current
            }
        } catch {
            return false
        }
    }

    private func ensureStaged(
        _ media: DailySubmitAnswerOperationPayload.Media, for instance: UUID, in store: any DailyAnswerMediaDraftStoring
    ) throws -> Bool {
        if let existing = store.stagedMediaData(instanceID: instance) {
            return !existing.isEmpty && (media.stagedData == nil || media.stagedData == existing)
        }
        guard let fallback = media.stagedData, !fallback.isEmpty else { return false }
        try store.writeStagedMedia(fallback, instanceID: instance)
        return store.stagedMediaData(instanceID: instance) == fallback
    }

    /// A completed send owns only the bytes it actually used. A replacement
    /// selected in the meantime still belongs to the composer.
    func removeSubmittedMedia(
        _ instance: UUID, sent: Data, owner: UUID, mediaStore: any DailyAnswerMediaDraftStoring,
        token: LocalPrivacyWriteGuard.Token
    ) {
        try? LocalPrivacyWriteGuard.shared.write(ownerUserID: owner, token: token) {
            guard try load(for: owner)[instance]?.media == nil,
                  mediaStore.stagedMediaData(instanceID: instance) == sent else { return }
            mediaStore.removeStagedMedia(instanceID: instance)
        }
    }

    private func persist(_ drafts: [UUID: DailyAnswerDraft], for userID: UUID) throws {
        guard !drafts.isEmpty else {
            defaults.removeObject(forKey: key(for: userID))
            return
        }

        let envelope = DraftEnvelope(
            schemaVersion: Self.schemaVersion,
            drafts: Dictionary(uniqueKeysWithValues: drafts.map { ($0.key.uuidString, $0.value) })
        )

        try defaults.setPrivateData(encoder.encode(envelope), forKey: key(for: userID))
    }

    private func map(_ raw: [String: DailyAnswerDraft]) -> [UUID: DailyAnswerDraft] {
        raw.reduce(into: [:]) { result, entry in
            if let instanceID = UUID(uuidString: entry.key) {
                result[instanceID] = entry.value
            }
        }
    }
}

/// Versioned container so the on-disk format can evolve as new answer kinds add
/// fields to `DailyAnswerDraft`.
private struct DraftEnvelope: Codable {
    var schemaVersion: Int
    var drafts: [String: DailyAnswerDraft]
}
