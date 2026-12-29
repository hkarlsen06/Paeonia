import CryptoKit
import Foundation

/// What a person sends from iOS's share menu, on its way to the app. The extension seals it (`ShareSeal`)
/// and leaves it in the app group. The app opens it and puts it in its own outbox (`ShareInbox`).
nonisolated struct SharedParcel: Codable, Equatable, Sendable {
    enum Place: Codable, Hashable, Sendable {
        case justUs
        case story
        case memories
        /// The chat of the question with this id.
        case question(UUID)

        /// Takes a link or a text.
        var isChat: Bool {
            switch self {
            case .justUs, .question: true
            case .story, .memories: false
            }
        }
    }

    /// How long a video may be, in milliseconds, as in the app.
    enum VideoLimit: Int, Sendable { case story = 60_000, chat = 180_000 }

    /// One file beside the manifest, named by its place in the list.
    enum Item: String, Codable, Sendable {
        /// As the other app gave it. The app makes it smaller and drops the place and the camera, as it does with
        /// a photo picked in the chat.
        case photo
        /// Made small in the share menu, because iOS stops the video encoder while the app is in the background.
        case video
    }

    /// Fixed when the share menu opens, so two taps on Send make one parcel. The writes get their ids from it, so
    /// the app finds them in its outbox when it meets the same parcel again.
    let id: UUID
    let sharedAt: Date
    /// In the order the list shows them.
    let places: [Place]
    var memoryTitle = ""
    /// A link or a text, which goes to chats alone, before the photos and videos.
    var text: String?
    /// In the order the other app hands them over.
    var items: [Item] = []

    /// A video that runs a moment over is cut to this, and the app gives no greater length for it. One file goes to
    /// every place, so the shortest one counts.
    var videoLimit: VideoLimit { places.contains(.story) ? .story : .chat }
}

/// The questions and the key the app leaves for the share menu. Nothing here can open a parcel.
nonisolated struct ShareDoor: Codable, Equatable, Sendable {
    struct Question: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let title: String
        let date: Date
    }

    /// One person in one couple on this phone. Another couple or person gets another one.
    let id: UUID
    let publicKey: Data
    var questions: [Question]
    /// iOS may start Paeonia for what is shared. Only the app can ask iOS about it (Background App Refresh).
    var startsApp = false
}

/// Where parcels lie in the app group.
///
///     ShareMenu/door                     the id of the door that is open now, and nothing else
///     ShareMenu/lapse                    empty, from when the couple's subscription last ended
///     ShareMenu/packing/<parcel>/        being written by the extension
///     ShareMenu/ready/<door>.<parcel>/   waiting for the app
///     ShareMenu/tries/<parcel>           how the app's tries went (`ShareTries`)
///     ShareMenu/lost                     empty, until the person knows that something was given up
nonisolated struct ShareFolder: Sendable {
    let root: URL

    static let appGroup = "group.no.paeonia.app"
    static let manifest = "manifest"
    /// The extension tells an open app that a parcel is ready. It carries nothing.
    static let notification = "no.paeonia.app.share-ready"

    static var shared: ShareFolder? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            .map { ShareFolder(root: $0.appending(path: "ShareMenu", directoryHint: .isDirectory)) }
    }

    private var packing: URL { root.appending(path: "packing", directoryHint: .isDirectory) }
    private var ready: URL { root.appending(path: "ready", directoryHint: .isDirectory) }
    private var doorFile: URL { root.appending(path: "door") }
    private var lapseFile: URL { root.appending(path: "lapse") }

    // MARK: - The door

    /// The keychain survives when the app is deleted, but the app group doesn't. A door counts only while this
    /// file names it.
    var openDoor: UUID? {
        (try? String(contentsOf: doorFile, encoding: .utf8)).flatMap(UUID.init(uuidString:))
    }

    /// Readable from the first unlock after a restart, so a phone that locks while the menu seals doesn't look like
    /// one where nobody is signed in. It holds a random id and nothing else.
    func open(_ door: UUID) throws {
        try createRoot()
        try Data(door.uuidString.utf8)
            .write(to: doorFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Nothing more can be shared. What waits already stays.
    func close() throws { try Self.remove(doorFile) }

    /// The couple has no subscription from now on. Marks everything that waits.
    func markLapse() throws {
        guard !readyParcels().isEmpty else { return }
        try Self.remove(lapseFile)
        try Data().write(to: lapseFile)
    }

    func removeAll() throws { try Self.remove(root) }

    // MARK: - Packing

    func beginPacking(_ parcel: UUID) throws -> URL {
        try createRoot()
        let folder = packing.appending(path: parcel.uuidString, directoryHint: .isDirectory)
        try Self.remove(folder)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return folder
    }

    /// Hands the parcel over in one move. It fails when this parcel is handed over already, or when the couple's
    /// door has closed since the share menu opened.
    func handOver(_ parcel: UUID, through door: UUID) throws {
        guard openDoor == door else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.createDirectory(at: ready, withIntermediateDirectories: true)
        try FileManager.default.moveItem(
            at: packing.appending(path: parcel.uuidString), to: ready.appending(path: Self.name(parcel, door)))
    }

    func stopPacking(_ parcel: UUID) { try? Self.remove(packing.appending(path: parcel.uuidString)) }

    /// Removes what a share menu that iOS closed left behind. One that still packs keeps changing its folder.
    func removeAbandoned(before date: Date) {
        for folder in Self.contents(of: packing) where Self.changed(folder).map({ $0 < date }) ?? true {
            try? Self.remove(folder)
        }
    }

    // MARK: - Ready parcels

    struct Ready: Equatable, Sendable {
        let door: UUID
        let parcel: UUID
        let folder: URL
        let handedOverAt: Date
        /// The couple had no subscription for a while as this waited here.
        let waitedForSubscription: Bool
    }

    /// Oldest first.
    func readyParcels() -> [Ready] {
        let lapse = Self.changed(lapseFile)
        return Self.contents(of: ready).compactMap { folder in
            let ids = folder.lastPathComponent.split(separator: ".").compactMap { UUID(uuidString: String($0)) }
            guard ids.count == 2 else { return nil }
            let date = Self.changed(folder) ?? .distantPast
            return Ready(
                door: ids[0], parcel: ids[1], folder: folder, handedOverAt: date,
                waitedForSubscription: lapse.map { date <= $0 } ?? false)
        }
        .sorted { ($0.handedOverAt, $0.parcel.uuidString) < ($1.handedOverAt, $1.parcel.uuidString) }
    }

    func remove(_ parcel: Ready) throws { try Self.remove(parcel.folder) }

    private static func name(_ parcel: UUID, _ door: UUID) -> String { "\(door.uuidString).\(parcel.uuidString)" }

    private func createRoot() throws {
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var folder = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    private static func contents(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    }

    private static func changed(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func remove(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {}
    }
}
