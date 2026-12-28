import Foundation

/// The older history Search has read, and what the phone recognised in the couple's photos. They stay on
/// this phone so Search has them at once, also offline, and asks the server only for what changed.
///
/// Every file is sealed with a key that never leaves this phone, readable only while the phone is
/// unlocked, and left out of backups. The seal names the person and the couple, so a file opens for
/// nobody else. The privacy purge deletes all of it when somebody signs out, leaves the relationship,
/// loses access, takes back their yes to private topics or gets a new encryption archive.
actor HistoryArchive {
    static let shared = HistoryArchive()

    /// Whose history it is.
    nonisolated struct Owner: Hashable, Sendable {
        let userID: UUID
        let coupleID: UUID
    }

    /// Everything but the chats.
    nonisolated struct Rest: Codable, Equatable, Sendable {
        var questions: [DailyQuestionRow] = []
        var answers: [DailyAnswerDetailRow] = []
        var letters: [Letter] = []
        var storyChain: [RemoteStoryChainHistoryItem] = []
        var wholeStories: [RemoteStoryChainStory] = []
        /// By topic key.
        var topics: [String: ArchivedTopic] = [:]
    }

    static let folder = "SearchArchive"
    /// Change it with the shape of a stored type. A file sealed under another one is deleted and read
    /// from the server again.
    private static let format = "searchArchive.v2"
    private static let restName = "rest"
    /// Change it to have every photo looked at again, after a change in what `PhotoContents` keeps.
    private static let photosName = "photos.v1"
    private static let readDatesName = "readDates.v1"
    /// An empty file that says something from a private topic may be in the archive.
    private static let privateName = "private"

    nonisolated let directoryURL: URL
    private var purges = 0

    init(directoryURL: URL = HistoryArchive.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
    }

    nonisolated static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folder, isDirectory: true)
    }

    /// Changes with every purge, so what was read before one is not written after it.
    func purgeCount() -> Int { purges }

    /// The chats Search still reads, by thread. Any other chat is deleted: the phone has all of it, or
    /// nobody can open it any longer.
    func chats(_ threadIDs: Set<UUID>, of owner: Owner) -> [UUID: ArchivedChat] {
        let names = Set(threadIDs.map(Self.name))
            .union([Self.restName, Self.photosName, Self.readDatesName, Self.privateName])
        for file in files(of: owner) where !names.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
        var found: [UUID: ArchivedChat] = [:]
        for id in threadIDs { found[id] = read(Self.name(id), of: owner) }
        return found
    }

    func rest(of owner: Owner) -> Rest {
        read(Self.restName, of: owner) ?? Rest()
    }

    /// What the phone recognised in the couple's photos, by the photo's asset.
    func photos(of owner: Owner) -> [UUID: PhotoContents] {
        read(Self.photosName, of: owner) ?? [:]
    }

    func save(_ photos: [UUID: PhotoContents], of owner: Owner, unlessPurgedSince purgeCount: Int) {
        write(photos, name: Self.photosName, of: owner, unlessPurgedSince: purgeCount)
    }

    /// How the server dated each chat the phone has all of when this phone last read it, by thread. While that
    /// date stays the same, the phone's copy is right.
    func readDates(of owner: Owner) -> [UUID: Date] {
        read(Self.readDatesName, of: owner) ?? [:]
    }

    func save(_ readDates: [UUID: Date], of owner: Owner, unlessPurgedSince purgeCount: Int) {
        write(readDates, name: Self.readDatesName, of: owner, unlessPurgedSince: purgeCount)
    }

    func save(_ chat: ArchivedChat, of owner: Owner, unlessPurgedSince purgeCount: Int) {
        write(chat, name: Self.name(chat.threadID), of: owner, unlessPurgedSince: purgeCount)
    }

    func save(_ rest: Rest, of owner: Owner, unlessPurgedSince purgeCount: Int) {
        write(rest, name: Self.restName, of: owner, unlessPurgedSince: purgeCount)
    }

    /// Mail learned the letter is gone. A page already on its way must not put it back.
    func forgetLetter(_ id: UUID, of owner: Owner) {
        purges += 1
        var copy = rest(of: owner)
        guard copy.letters.contains(where: { $0.id == id }) else { return }
        copy.letters.removeAll { $0.id == id }
        save(copy, of: owner, unlessPurgedSince: purges)
    }

    /// Call it before anything from a private topic is saved.
    func expectPrivateTopics(of owner: Owner) {
        let mark = folder(of: owner).appendingPathComponent(Self.privateName, isDirectory: false)
        guard !FileManager.default.fileExists(atPath: mark.path) else { return }
        try? AppStoragePrivacy.write(Data(), to: mark, complete: true)
    }

    /// The person took back their yes to private topics. Their answers, chats and photos can be in every
    /// file, so all of them go, and the next search reads the rest again.
    func forgetPrivateTopics() {
        let people = (try? FileManager.default.contentsOfDirectory(
            at: directoryURL, includingPropertiesForKeys: nil
        )) ?? []
        guard people.contains(where: {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(Self.privateName).path)
        }) else { return }
        clearAll()
    }

    func clearAll() {
        purges += 1
        try? FileManager.default.removeItem(at: directoryURL)
    }

    private static func name(_ threadID: UUID) -> String { threadID.uuidString.lowercased() }

    private func folder(of owner: Owner) -> URL {
        directoryURL.appendingPathComponent(owner.userID.uuidString.lowercased(), isDirectory: true)
    }

    private func files(of owner: Owner) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder(of: owner), includingPropertiesForKeys: nil)) ?? []
    }

    private func seal(_ name: String, of owner: Owner) -> String {
        [Self.format, owner.userID.uuidString, owner.coupleID.uuidString, name].joined(separator: ".")
    }

    private func read<Value: Decodable>(_ name: String, of owner: Owner) -> Value? {
        let file = folder(of: owner).appendingPathComponent(name, isDirectory: false)
        guard let sealed = try? Data(contentsOf: file) else { return nil }
        do {
            let clear = try AppPrivatePreferences.open(sealed, key: seal(name, of: owner))
            return try JSONDecoder().decode(Value.self, from: clear)
        } catch {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
    }

    private func write(
        _ value: some Encodable, name: String, of owner: Owner, unlessPurgedSince purgeCount: Int
    ) {
        guard purges == purgeCount, let clear = try? JSONEncoder().encode(value),
              let sealed = try? AppPrivatePreferences.seal(clear, key: seal(name, of: owner)) else { return }
        let file = folder(of: owner).appendingPathComponent(name, isDirectory: false)
        try? AppStoragePrivacy.write(sealed, to: file, complete: true)
    }
}
