import Foundation

/// The cache's files for each user: `core.json` for the summaries and marks, and one
/// `subject-<id>.json` for each question, memory and story chat.
nonisolated struct ThreadChatCacheFiles: Sendable {
    private static let schemaVersion = 7
    private static let subjectFilePrefix = "subject-"

    let directoryURL: URL

    func coreURL(_ ownerUserID: UUID) -> URL {
        ownerURL(ownerUserID).appendingPathComponent("core.json")
    }

    func subjectURL(_ ownerUserID: UUID, _ key: String) -> URL {
        ownerURL(ownerUserID).appendingPathComponent("\(Self.subjectFilePrefix)\(key).json")
    }

    /// The subjects the user has a file for.
    func subjectKeys(_ ownerUserID: UUID) -> Set<String> {
        (try? savedSubjectKeys(ownerUserID)) ?? []
    }

    /// During a change of archive an unreadable directory must be retried.
    func savedSubjectKeys(_ ownerUserID: UUID) throws -> Set<String> {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: ownerURL(ownerUserID).path)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch CocoaError.fileNoSuchFile {
            return []
        }
        return Set(names.compactMap { name in
            guard name.hasPrefix(Self.subjectFilePrefix), name.hasSuffix(".json") else { return nil }
            return String(name.dropFirst(Self.subjectFilePrefix.count).dropLast(".json".count))
        })
    }

    func read<Document: Codable>(_ type: Document.Type, from url: URL) -> Document? {
        try? load(type, from: url)
    }

    func load<Document: Codable>(_: Document.Type, from url: URL) throws -> Document? {
        let data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return nil }
        guard let envelope = try? Self.decoder.decode(ThreadChatCacheEnvelope<Document>.self, from: data),
              envelope.schemaVersion == Self.schemaVersion else { return nil }
        return envelope.document
    }

    func write<Document: Codable>(_ document: Document, to url: URL) {
        try? persist(document, to: url)
    }

    func persist<Document: Codable>(_ document: Document, to url: URL) throws {
        let envelope = ThreadChatCacheEnvelope(schemaVersion: Self.schemaVersion, document: document)
        try AppStoragePrivacy.write(Self.encoder.encode(envelope), to: url)
    }

    func removeAll() {
        guard FileManager.default.fileExists(atPath: directoryURL.path) else { return }
        try? FileManager.default.removeItem(at: directoryURL)
    }

    /// Writes `chats` over what `ownerUserID` has of them, and then deletes every other file. In that order, so an
    /// app that is closed halfway has lost none of them.
    func keepOnly(_ chats: [String: ThreadChatSubjectDocument], of ownerUserID: UUID) {
        let files = FileManager.default
        var kept: Set<String> = []
        for (key, chat) in chats {
            let url = subjectURL(ownerUserID, key)
            // On a full disk there is room once the old file is gone.
            if (try? persist(chat, to: url)) == nil {
                try? files.removeItem(at: url)
                write(chat, to: url)
            }
            kept.insert(url.lastPathComponent)
        }
        let owner = ownerURL(ownerUserID)
        let others = { (folder: URL, kept: Set<String>) in
            ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !kept.contains($0) }
                .map { folder.appendingPathComponent($0) }
        }
        for url in others(owner, kept) + others(directoryURL, [owner.lastPathComponent]) {
            try? files.removeItem(at: url)
        }
    }

    private func ownerURL(_ ownerUserID: UUID) -> URL {
        directoryURL.appendingPathComponent(ownerUserID.uuidString.lowercased(), isDirectory: true)
    }

    // Keeps milliseconds. Plain `.iso8601` drops them, which left read marks just
    // before the server's message times, so read chats came back as unread.
    private static var encoder: JSONEncoder { PaeoniaConvexClient.encoder }

    private static var decoder: JSONDecoder { PaeoniaConvexClient.decoder }
}
