import Foundation

/// What a games cache keeps for one signed-in person.
nonisolated protocol GamesPersistedDocument: Codable, Equatable, Sendable {
    /// The empty document, for a person with no file yet.
    init()
    func persisted() -> Self
}

nonisolated extension GamesPersistedDocument {
    func persisted() -> Self { self }
}

/// A games cache file could not be written, for example on a full disk.
nonisolated struct GamesDocumentNotWritten: Error {}

/// The file storage behind the games caches: one JSON file per signed-in person
/// under `directoryURL`. A cache actor owns one store, so all access is serial.
///
/// A person's file is read and decoded once. The decoded document stays in
/// memory, and a write encodes it again only when the document changed.
///
/// A store made with `init(inMemory:ownerUserID:)` never reads or writes a file.
nonisolated struct GamesDocumentStore<Document: GamesPersistedDocument> {
    private struct Envelope: Codable {
        let schemaVersion: Int
        let ownerUserID: UUID
        let document: Document
    }

    /// Nil for a store that only lives in memory.
    private let directoryURL: URL?
    /// Bump when a stored type gains a required field. A file with another
    /// version reads as empty.
    private let schemaVersion: Int
    private var loaded: [UUID: Document] = [:]
    /// People whose last write failed, so the next save writes even an unchanged document.
    private var unwritten: Set<UUID> = []

    init(directoryURL: URL, schemaVersion: Int) {
        self.directoryURL = directoryURL
        self.schemaVersion = schemaVersion
    }

    /// Keeps documents in memory only, for tests and the developer scenarios. It
    /// starts with `document` when there is an owner for it.
    init(inMemory document: Document = Document(), ownerUserID: UUID? = nil) {
        directoryURL = nil
        schemaVersion = 0
        if let ownerUserID {
            loaded[ownerUserID] = document
        }
    }

    /// The directory the app keeps `name` in.
    static func defaultDirectoryURL(named name: String) -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name, isDirectory: true)
    }

    mutating func document(ownerUserID: UUID) -> Document {
        if let document = loaded[ownerUserID] { return document }
        let document = readFile(ownerUserID: ownerUserID) ?? Document()
        loaded[ownerUserID] = document
        return document
    }

    /// Keeps `document`, and writes the file unless nothing changed.
    mutating func save(_ document: Document, ownerUserID: UUID) {
        guard document != self.document(ownerUserID: ownerUserID) || unwritten.contains(ownerUserID) else { return }
        loaded[ownerUserID] = document
        if writeFile(document, ownerUserID: ownerUserID) {
            unwritten.remove(ownerUserID)
        } else {
            unwritten.insert(ownerUserID)
        }
    }

    /// Changes the person's document in memory and writes it if the change made
    /// a difference. Returns what `change` returns.
    @discardableResult
    mutating func update<Result>(ownerUserID: UUID, _ change: (inout Document) -> Result) -> Result {
        var copy = document(ownerUserID: ownerUserID)
        let result = change(&copy)
        save(copy, ownerUserID: ownerUserID)
        return result
    }

    /// Like `update`, for a change the caller must not forget until it is on disk.
    /// Throws when the file could not be written, and then keeps the document as
    /// it was, so the caller can make the same change again later.
    @discardableResult
    mutating func updateOnDisk<Result>(ownerUserID: UUID, _ change: (inout Document) -> Result) throws -> Result {
        let kept = document(ownerUserID: ownerUserID)
        var copy = kept
        let result = change(&copy)
        guard copy != kept || unwritten.contains(ownerUserID) else { return result }
        guard writeFile(copy, ownerUserID: ownerUserID) else { throw GamesDocumentNotWritten() }
        loaded[ownerUserID] = copy
        unwritten.remove(ownerUserID)
        return result
    }

    /// Forgets every document in memory and deletes the files.
    mutating func clear() {
        loaded = [:]
        unwritten = []
        guard let directoryURL, FileManager.default.fileExists(atPath: directoryURL.path) else { return }
        try? FileManager.default.removeItem(at: directoryURL)
    }

    /// Keeps only `rest` of every person's document, in memory and on disk. A file with nothing left in it is
    /// deleted, and so is one that can't be read or written again, because what must go may still be in it.
    mutating func reduceAll(to rest: (Document) -> Document) {
        let files = directoryURL.flatMap {
            try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
        } ?? []
        let onDisk = files.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
        var kept: Set<String> = []
        for owner in Set(loaded.keys).union(onDisk) {
            let document = rest(document(ownerUserID: owner))
            loaded[owner] = document
            unwritten.remove(owner)
            guard document != Document() else { continue }
            if writeFile(document, ownerUserID: owner) {
                if let name = fileURL(for: owner)?.lastPathComponent { kept.insert(name) }
            } else {
                unwritten.insert(owner)
            }
        }
        for file in files where !kept.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func readFile(ownerUserID: UUID) -> Document? {
        guard let fileURL = fileURL(for: ownerUserID),
              let data = try? Data(contentsOf: fileURL),
              let envelope = try? PaeoniaConvexClient.decoder.decode(Envelope.self, from: data),
              envelope.schemaVersion == schemaVersion,
              envelope.ownerUserID == ownerUserID
        else {
            return nil
        }
        return envelope.document.persisted()
    }

    /// Returns false when the file could not be written, for example on a full disk.
    /// A store in memory has no file to write.
    private func writeFile(_ document: Document, ownerUserID: UUID) -> Bool {
        guard let fileURL = fileURL(for: ownerUserID) else { return true }
        let envelope = Envelope(schemaVersion: schemaVersion, ownerUserID: ownerUserID, document: document.persisted())
        do {
            let data = try PaeoniaConvexClient.encoder.encode(envelope)
            try AppStoragePrivacy.write(data, to: fileURL)
            return true
        } catch {
            return false
        }
    }

    private func fileURL(for ownerUserID: UUID) -> URL? {
        directoryURL?.appendingPathComponent(ownerUserID.uuidString.lowercased() + ".json", isDirectory: false)
    }
}
