import Foundation

/// The couple's reactions on stories, memories, drawings and game creations as the server last
/// sent them, for one signed-in person, so they show offline and right after launch.
protocol ReactionsCaching: Actor {
    func rows(ownerUserID: UUID) -> [ReactionRow]
    /// Where the live feed goes on from for `coupleID`. Nil means from the start.
    func cursor(ownerUserID: UUID, coupleID: UUID) -> String?
    /// The live feed's write: one page of changes and the cursor after it. The cursor only moves
    /// forward, since the feed reads a little before it again. A page of another couple than the
    /// stored one starts over.
    func apply(_ page: RemoteReactions, ownerUserID: UUID)
    /// Called when the person leaves the paired state, so nothing stays on the phone.
    func clearAll()
}

actor FileReactionsCache: ReactionsCaching {
    static let shared = FileReactionsCache()

    /// Bump when a stored type gains a required field. A file with another version reads as empty.
    private static let schemaVersion = 2

    private let directoryURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var cachedEnvelopes: [UUID: Envelope] = [:]

    init(directoryURL: URL = FileReactionsCache.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
    }

    nonisolated static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ReactionsCache", isDirectory: true)
    }

    func rows(ownerUserID: UUID) -> [ReactionRow] {
        envelope(ownerUserID: ownerUserID)?.rows ?? []
    }

    func cursor(ownerUserID: UUID, coupleID: UUID) -> String? {
        guard let stored = envelope(ownerUserID: ownerUserID), stored.coupleID == coupleID else { return nil }
        return stored.cursor
    }

    func rewindAfterHistoryChange(owner: UUID, couple: UUID, historyChanged: Bool = false) throws {
        guard var updated = try loadEnvelope(ownerUserID: owner),
              historyChanged || (updated.coupleID == couple && updated.cursor != nil) else { return }
        if historyChanged { updated.rows = [] }
        updated.cursor = nil
        try AppStoragePrivacy.write(encoder.encode(updated), to: fileURL(for: owner))
        cachedEnvelopes[owner] = updated
    }

    func apply(_ page: RemoteReactions, ownerUserID: UUID) {
        let stored = envelope(ownerUserID: ownerUserID).flatMap { $0.coupleID == page.coupleID ? $0 : nil }
        let updated = Envelope(
            schemaVersion: Self.schemaVersion,
            ownerUserID: ownerUserID,
            coupleID: page.coupleID,
            cursor: ReactionFeedCursor.later(stored?.cursor, page.nextCursor),
            rows: ReactionChange.applying(page.reactions, to: stored?.rows ?? [])
        )
        guard updated != stored else { return }
        cachedEnvelopes[ownerUserID] = updated
        guard let data = try? encoder.encode(updated) else { return }
        try? AppStoragePrivacy.write(data, to: fileURL(for: ownerUserID))
    }

    func clearAll() {
        cachedEnvelopes.removeAll()
        guard FileManager.default.fileExists(atPath: directoryURL.path) else { return }
        try? FileManager.default.removeItem(at: directoryURL)
    }

    private func fileURL(for ownerUserID: UUID) -> URL {
        directoryURL.appendingPathComponent(ownerUserID.uuidString.lowercased() + ".json", isDirectory: false)
    }

    private func envelope(ownerUserID: UUID) -> Envelope? {
        try? loadEnvelope(ownerUserID: ownerUserID)
    }

    private func loadEnvelope(ownerUserID: UUID) throws -> Envelope? {
        if let cached = cachedEnvelopes[ownerUserID] {
            return cached
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL(for: ownerUserID))
        } catch CocoaError.fileReadNoSuchFile { return nil }
        guard let decoded = try? decoder.decode(Envelope.self, from: data),
              decoded.schemaVersion == Self.schemaVersion,
              decoded.ownerUserID == ownerUserID
        else {
            return nil
        }
        cachedEnvelopes[ownerUserID] = decoded
        return decoded
    }

    private struct Envelope: Codable, Equatable {
        let schemaVersion: Int
        let ownerUserID: UUID
        let coupleID: UUID
        var cursor: String?
        var rows: [ReactionRow]
    }
}
