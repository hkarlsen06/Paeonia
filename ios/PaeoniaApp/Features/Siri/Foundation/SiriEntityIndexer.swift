import AppIntents
import CoreSpotlight
import CryptoKit
import Foundation
import GeoToolbox
import Intents

/// The one call the privacy purge makes into Spotlight and Siri. The protocol keeps the OS out
/// of the purge's tests.
nonisolated protocol SiriEntityIndexClearing: Sendable {
    /// Removes every Paeonia entity from Spotlight and every message donated to Siri. Safe to repeat.
    func removeAllEntities() async throws
}

/// A removal that outlived its deadline and keeps running. Core Spotlight and SiriKit can stop
/// answering without failing: on an iPad, `INInteraction.deleteAll()` took over two minutes
/// while sign-in and the encryption check waited on it.
nonisolated struct SiriEntityRemovalStalled: Error {
    let removal: Task<Void, any Error>
}

nonisolated extension SiriEntityIndexClearing {
    /// `removeAllEntities`, waiting at most `deadline` before it throws `SiriEntityRemovalStalled`.
    func removeAllEntities(within deadline: Duration) async throws {
        let removal = Task { try await removeAllEntities() }
        do {
            try await PaeoniaConvexClient.withDeadline(deadline) { try await removal.value }
        } catch let error as URLError where error.code == .timedOut {
            throw SiriEntityRemovalStalled(removal: removal)
        }
    }
}

/// Keeps Spotlight's index of the couple's dates, memories and memory photos equal to what
/// the person sees in the app. After a write to memories, dates, queued writes or access, it
/// rebuilds the entities from the caches, indexes the new and changed ones and deletes the
/// removed ones. Without access and while App Lock is on, it empties the index and forgets the
/// messages donated to Siri. The privacy purge clears both too, through `removeAllEntities` on
/// sign-out, account deletion, leaving and lost access.
@MainActor
final class SiriEntityIndexer: SiriEntityIndexClearing {
    nonisolated static let shared = SiriEntityIndexer()

    private nonisolated struct Indexed: Equatable, Sendable {
        var people: [UUID: String] = [:]
        var conversations: [UUID: String] = [:]
        var messages: [UUID: String] = [:]
        var calendars: [String: String] = [:]
        var dates: [CoupleDateID: String] = [:]
        var memories: [UUID: String] = [:]
        var photos: [MemoryPhotoID: String] = [:]
    }

    /// Core Spotlight's index is safe to use from any thread, which its Swift type doesn't say.
    private nonisolated(unsafe) let index = CSSearchableIndex(
        name: "no.paeonia.app.entities.protected", protectionClass: .complete
    )
    /// What the index holds, as each entity's id and shown values. Nil when unknown, so the
    /// next pass replaces everything of each type.
    private var indexed: Indexed?
    /// Bumped by every removal, so a pass that started before one never writes after it.
    private var generation = 0
    private var observation: Task<Void, Never>?
    private var burstPass: Task<Void, Never>?
    private var isRefreshing = false
    /// A pass asked for while one ran, and whether it must rewrite everything.
    private var pendingForce: Bool?
    /// The index and Siri's messages were emptied because App Lock is on or the couple has no
    /// access, so later passes leave them alone.
    private var isEmptied = false

    /// Persisted digest of the last successfully indexed entity set, so unchanged cold launches
    /// skip deleting and re-indexing all 7 entity types over CoreSpotlight XPC.
    private static let persistedDigestKey = "no.paeonia.siri.entityIndexDigest.v2"

    private nonisolated init() {}

    /// Indexes what is on the phone now (after a short launch grace so cold-start rendering runs
    /// uncontested) and follows later writes for the life of the app.
    func start() {
        guard observation == nil else { return }
        let changes = LocalStoreChanges.changes(
            in: .memories, .coupleDates, .pendingOperations, .access,
            .threadChat, .stories, .dailyChallenge, .topics
        )
        observation = Task { [weak self] in
            // Let cold launch and the Home map intro settle before starting Spotlight scans.
            try? await Task.sleep(for: .milliseconds(3_500))
            guard !Task.isCancelled else { return }
            await self?.refresh()
            for await _ in changes {
                self?.refreshAfterBurst()
            }
        }
    }

    /// A burst of writes settles into one pass a second after its first write. The stream
    /// yields each domain of a burst on its own, so waiting per write gave one pass per domain.
    private func refreshAfterBurst() {
        guard burstPass == nil else { return }
        burstPass = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.burstPass = nil
            await self?.refresh()
        }
    }

    /// `force` rewrites every entity, for Spotlight's reindex request. One pass runs at a time,
    /// and a request that arrives meanwhile runs once more after it.
    func refresh(force: Bool = false) async {
        guard !isRefreshing else {
            pendingForce = (pendingForce ?? false) || force
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        var next: Bool? = force
        while let force = next {
            pendingForce = nil
            await pass(force: force)
            next = pendingForce
        }
    }

    private func pass(force: Bool) async {
        // Spotlight shows indexed text to whoever holds the unlocked phone, without opening the
        // app. App Lock is there to stop that person, so the index stays empty while it is on.
        // Without access to the couple, as after a subscription ends or the relationship ends,
        // the app shows none of it, so Spotlight shows none of it either.
        let started = generation
        try? await removeLegacyIndex()
        let access = AppLockModel.shared.isEnabled ? nil : await SiriAppContext.shared.access()
        guard let couple = access?.couple else { return await emptyOnce() }
        guard generation == started else { return }
        isEmptied = false
        await indexContents(of: couple, force: force, started: started)
    }

    private func indexContents(of couple: SiriCouple, force: Bool, started: Int) async {
        let dates = await SiriContent.dates(for: couple)
        let records = await SiriContent.memories(for: couple)
        let chats = await SiriChats.snapshot(for: couple, preloadedMemories: records)
        guard generation == started else { return }
        let prepared = await Self.prepareIndexData(
            couple: couple, dates: dates, records: records, chats: chats
        )
        let wanted = prepared.wanted
        let wantedDigest = prepared.digest
        guard generation == started else { return }
        if !force, indexed == nil,
           UserDefaults.standard.privateString(forKey: Self.persistedDigestKey) == wantedDigest {
            indexed = wanted
            return
        }
        guard force || wanted != indexed else { return }
        let previous = force ? nil : indexed
        indexed = nil
        do {
            try await sync(prepared.people, wanted.people, previous?.people, started)
            try await sync(chats.conversations, wanted.conversations, previous?.conversations, started)
            try await sync(chats.messages, wanted.messages, previous?.messages, started)
            try await sync([CoupleCalendarEntity.shared], wanted.calendars, previous?.calendars, started)
            try await sync(dates, wanted.dates, previous?.dates, started)
            try await sync(prepared.memories, wanted.memories, previous?.memories, started)
            try await sync(prepared.photos, wanted.photos, previous?.photos, started)
            if generation == started {
                indexed = wanted
                try UserDefaults.standard.setPrivateData(Data(wantedDigest.utf8), forKey: Self.persistedDigestKey)
            }
        } catch {
            UserDefaults.standard.removeObject(forKey: Self.persistedDigestKey)
            // The next write or launch tries again with a full rewrite.
        }
    }

    private nonisolated struct PreparedIndexData: Sendable {
        let memories: [MemoryAlbumEntity]
        let photos: [MemoryPhotoEntity]
        let people: [ChatPersonEntity]
        let wanted: Indexed
        let digest: String
    }

    @concurrent
    private nonisolated static func prepareIndexData(
        couple: SiriCouple,
        dates: [CoupleDateEntity],
        records: [MemoryRecord],
        chats: SiriChats.Snapshot
    ) async -> PreparedIndexData {
        let memories = records.map(MemoryAlbumEntity.init)
        let photos = MemoryPhotoEntity.all(in: records)
        let people = SiriChats.people(couple)
        let wanted = Indexed(
            people: Dictionary(uniqueKeysWithValues: people.map { ($0.id, $0.name) }),
            conversations: Dictionary(uniqueKeysWithValues: chats.conversations.map { ($0.id, Self.signature($0)) }),
            messages: Dictionary(uniqueKeysWithValues: chats.messages.map { ($0.id, Self.signature($0)) }),
            calendars: [CoupleCalendarEntity.shared.id: CoupleCalendarEntity.shared.title],
            dates: Dictionary(dates.map { ($0.id, Self.signature($0)) }, uniquingKeysWith: { first, _ in first }),
            memories: Dictionary(memories.map { ($0.id, Self.signature($0)) }, uniquingKeysWith: { first, _ in first }),
            photos: Dictionary(photos.map { ($0.id, Self.signature($0)) }, uniquingKeysWith: { first, _ in first })
        )
        return PreparedIndexData(
            memories: memories, photos: photos, people: people, wanted: wanted, digest: Self.digest(of: wanted)
        )
    }

    private nonisolated static func digest(of indexed: Indexed) -> String {
        var hasher = SHA256()
        func feed<Key: Hashable>(_ label: String, _ map: [Key: String]) {
            hasher.update(data: Data(label.utf8))
            for (key, value) in map.map({ (String(describing: $0.key), $0.value) }).sorted(by: { $0.0 < $1.0 }) {
                hasher.update(data: Data(key.utf8))
                hasher.update(data: Data([0]))
                hasher.update(data: Data(value.utf8))
                hasher.update(data: Data([1]))
            }
        }
        feed("people", indexed.people)
        feed("conversations", indexed.conversations)
        feed("messages", indexed.messages)
        feed("calendars", indexed.calendars)
        feed("dates", indexed.dates)
        feed("memories", indexed.memories)
        feed("photos", indexed.photos)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func emptyOnce() async {
        if !isEmptied, (try? await removeAllEntities()) != nil {
            isEmptied = true
        }
    }

    nonisolated func removeAllEntities() async throws {
        try await removeAll()
        try await INInteraction.deleteAll()
    }

    private func removeAll() async throws {
        generation += 1
        indexed = nil
        UserDefaults.standard.removeObject(forKey: Self.persistedDigestKey)
        try await index.deleteAllSearchableItems()
        try await removeLegacyIndex()
    }

    /// Earlier builds used a less restricted index and donated partner names to Siri.
    private func removeLegacyIndex() async throws {
        let done = "no.paeonia.siri.removedLegacyIndex.v1"
        guard !UserDefaults.standard.bool(forKey: done) else { return }
        UserDefaults.standard.removeObject(forKey: "no.paeonia.siri.entityIndexDigest.v1")
        try await CSSearchableIndex(name: "no.paeonia.app.entities").deleteAllSearchableItems()
        try await INInteraction.deleteAll()
        UserDefaults.standard.set(true, forKey: done)
    }

    private func sync<Entity: IndexedEntity>(
        _ entities: [Entity],
        _ wanted: [Entity.ID: String],
        _ previous: [Entity.ID: String]?,
        _ started: Int
    ) async throws {
        if let previous {
            let removed = previous.keys.filter { wanted[$0] == nil }
            if !removed.isEmpty {
                try await index.deleteAppEntities(identifiedBy: Array(removed), ofType: Entity.self)
            }
        } else {
            try await index.deleteAppEntities(ofType: Entity.self)
        }
        let changed = entities.filter { previous?[$0.id] != wanted[$0.id] }
        // A removal that ran while this pass waited wins.
        guard generation == started else { throw CancellationError() }
        if !changed.isEmpty {
            try await index.indexAppEntities(changed)
        }
    }

    private nonisolated static func signature(_ conversation: ChatConversationEntity) -> String {
        [conversation.displayName, String(conversation.previewText.characters), "\(conversation.isRead)",
         conversation.dateLastActive?.description ?? ""].joined(separator: "|")
    }

    private nonisolated static func signature(_ message: ChatMessageEntity) -> String {
        [String((message.body ?? AttributedString()).characters), "\(message.date)", "\(message.isRead)",
         message.conversation.displayName, message.author.name].joined(separator: "|")
    }

    private nonisolated static func signature(_ date: CoupleDateEntity) -> String {
        [date.title, "\(date.startDate)", "\(date.recurrence != nil)", "\(date.nextDate)"].joined(separator: "|")
    }

    private nonisolated static func signature(_ memory: MemoryAlbumEntity) -> String {
        [memory.notes, memory.name,
         "\(memory.creationDate.map(String.init(describing:)) ?? "")", memory.placeName ?? ""]
            .joined(separator: "|")
    }

    private nonisolated static func signature(_ photo: MemoryPhotoEntity) -> String {
        [
            photo.memoryTitle ?? "",
            photo.photoDescription ?? "",
            photo.creationDate.map(String.init(describing:)) ?? "",
            photo.location?.commonName ?? "",
        ].joined(separator: "|")
    }
}

/// Spotlight asks a query to index its entities again. Every query answers with the whole index.
extension IndexedEntityQuery {
    nonisolated func reindexEntities(
        for _: [Entity.ID], indexDescription _: CSSearchableIndexDescription
    ) async throws {
        await SiriEntityIndexer.shared.refresh(force: true)
    }

    nonisolated func reindexAllEntities(indexDescription _: CSSearchableIndexDescription) async throws {
        await SiriEntityIndexer.shared.refresh(force: true)
    }
}
