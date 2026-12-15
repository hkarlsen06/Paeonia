import Foundation
import Testing
@testable import PaeoniaApp

/// A delete by either partner reaches this phone as a changed row. The photo it took away
/// leaves this phone's cache then, not at sign-out, unless something still shows it.
struct DeletedMediaEvictionTests {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("DeletedMediaEvictionTests-\(UUID().uuidString)", isDirectory: true)

    enum MemoryChange: CaseIterable {
        case memoryDeleted
        case photoRemoved
        /// The phone drops its copy of a memory the server never kept under that id, such as one
        /// that joined a partner's memory after the partner deleted it.
        case copyRemoved
    }

    @Test(arguments: MemoryChange.allCases)
    func aMemoryPhotoLeavesTheCacheWhenItsMemoryStopsShowingIt(change: MemoryChange) async throws {
        let (owner, couple, memory, other) = (UUID(), UUID(), UUID(), UUID())
        let (removed, shared, kept) = (UUID(), UUID(), UUID())
        let photos = try await MemoryPhotos(directory: directory, cached: [removed, shared, kept])
        let localStore = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataMemoryRecordRepository(container: localStore.container, mediaCache: photos.service)
        let before = Date(timeIntervalSince1970: 100)
        try await repository.saveRemote([
            .fixture(ownerUserID: owner, memoryID: memory, coupleID: couple, title: "Harbour",
                     memoryMediaIDs: [removed, shared], syncUpdatedAt: before),
            .fixture(ownerUserID: owner, memoryID: other, coupleID: couple, title: "Ferry",
                     memoryMediaIDs: [shared, kept], syncUpdatedAt: before)
        ], ownerUserID: owner, mergePolicy: .preserveLocalChanges)

        let after = Date(timeIntervalSince1970: 200)
        switch change {
        case .memoryDeleted:
            try await repository.saveRemote([
                .fixture(ownerUserID: owner, memoryID: memory, coupleID: couple, title: "Harbour", revision: 2,
                         deletedAt: after, memoryMediaIDs: [removed, shared], syncUpdatedAt: after)
            ], ownerUserID: owner, mergePolicy: .preserveLocalChanges)
        case .photoRemoved:
            try await repository.saveRemote([
                .fixture(ownerUserID: owner, memoryID: memory, coupleID: couple, title: "Harbour", revision: 2,
                         memoryMediaIDs: [shared], syncUpdatedAt: after)
            ], ownerUserID: owner, mergePolicy: .preserveLocalChanges)
        case .copyRemoved:
            try await repository.remove(ownerUserID: owner, memoryID: memory)
        }

        #expect(await photos.isCached(removed) == false)
        #expect(await photos.isCached(shared), "the other memory still shows it")
        #expect(await photos.isCached(kept))
    }

    @Test func aDeletedStoryPhotoLeavesTheCache() async throws {
        let owner = UUID()
        let (deleted, kept) = (UUID(), UUID())
        let photos = try await MemoryPhotos(directory: directory, cached: [deleted, kept])
        let stories = FileStoriesCache(
            directoryURL: directory.appendingPathComponent("Stories", isDirectory: true),
            mediaCache: photos.service
        )
        let deletedStory = Story(id: UUID(), authorUserID: UUID(), mediaAssetID: deleted, caption: nil,
                                 createdAt: .now, seenAt: nil)
        let keptStory = Story(id: UUID(), authorUserID: UUID(), mediaAssetID: kept, caption: nil,
                              createdAt: .now, seenAt: nil)
        await stories.save(StoriesSnapshot(stories: [deletedStory, keptStory]), ownerUserID: owner)

        await stories.save(StoriesSnapshot(stories: [keptStory]), ownerUserID: owner)

        #expect(await photos.isCached(deleted) == false)
        #expect(await photos.isCached(kept))
    }

    @Test(arguments: [false, true])
    func anUnreadableStoryCannotKeepItsCachedFile(wasReadable: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = UUID()
        let photo = UUID(), kept = UUID()
        let photos = try await MemoryPhotos(directory: directory, cached: [photo, kept])
        let stories = FileStoriesCache(directoryURL: directory.appending(path: "Stories"), mediaCache: photos.service)
        var placeholder = Story(
            id: UUID(), authorUserID: UUID(), mediaAssetID: photo, caption: nil, createdAt: .now, seenAt: nil
        )
        let visible = Story(
            id: UUID(), authorUserID: UUID(), mediaAssetID: kept, caption: nil, createdAt: .now, seenAt: nil
        )
        let before = StoriesSnapshot(stories: wasReadable ? [placeholder, visible] : [visible])
        await stories.save(before, ownerUserID: owner)
        #expect(await photos.isCached(photo))
        placeholder.unreadable = true
        let next = StoriesSnapshot(stories: [placeholder, visible])
        if wasReadable {
            let generation = await stories.purgeGeneration
            let accepted = await stories.update(ownerUserID: owner, ifGeneration: generation) { $0 = next }
            #expect(accepted)
        } else {
            await stories.save(next, ownerUserID: owner)
        }
        #expect(await stories.snapshot(ownerUserID: owner) == next)
        #expect(await photos.isCached(photo) == false)
        #expect(await photos.isCached(kept))

        // A download may have finished after the first eviction. A replay must evict it too.
        let late = try await MemoryPhotos(directory: directory, cached: [photo])
        #expect(await late.isCached(photo))
        await stories.save(next, ownerUserID: owner)
        #expect(await late.isCached(photo) == false)
        #expect(await photos.isCached(kept))
    }

    @Test func thePartnersReplacedProfilePhotoLeavesTheCache() async throws {
        let owner = UUID()
        let (oldPhoto, newPhoto) = (UUID(), UUID())
        let diskCache = FileProfilePhotoImageCache(
            directoryURL: directory, encryption: try EncryptionFixture.makePair().alice
        )
        try await diskCache.storeProfilePhotoData(Data("old".utf8), for: oldPhoto)
        try await diskCache.storeProfilePhotoData(Data("new".utf8), for: newPhoto)
        let localStore = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataAccessSyncSnapshotRepository(
            container: localStore.container,
            profilePhotoCache: ProfilePhotoImageService(cache: diskCache, urlProvider: NoProfilePhotoURLs())
        )
        let couple = UUID()
        try await repository.save(snapshot(owner: owner, couple: couple, partnerPhoto: oldPhoto))

        try await repository.save(snapshot(owner: owner, couple: couple, partnerPhoto: newPhoto))

        #expect(await diskCache.profilePhotoData(for: oldPhoto) == nil)
        #expect(await diskCache.profilePhotoData(for: newPhoto) != nil)
    }

    private func snapshot(owner: UUID, couple: UUID, partnerPhoto: UUID) -> AccessSyncSnapshot {
        AccessSyncSnapshot(
            ownerUserID: owner,
            userEntitlement: nil,
            coupleEntitlement: nil,
            relationshipState: RemoteRelationshipState(
                coupleID: couple, relationshipStatus: .active, memberStatus: .active,
                acceptedInvite: false, partnerUserID: UUID(), partnerAccountName: "Panci",
                partnerProfilePhotoAssetID: partnerPhoto, startedOn: "2026-06-24",
                endedAt: nil, deleteAfter: nil, endedNoticeSeenAt: nil
            )
        )
    }
}

struct MemoryPhotos {
    let service: MemoryMediaImageService
    private let diskCache: MemoryMediaImageDiskCache
    private let encryption: PaeoniaEncryption

    init(directory: URL, cached: [UUID]) async throws {
        encryption = try EncryptionFixture.makePair().alice
        let mediaDirectory = directory.appendingPathComponent("MemoryMedia", isDirectory: true)
        diskCache = MemoryMediaImageDiskCache(directoryURL: mediaDirectory)
        service = MemoryMediaImageService(
            client: PaeoniaConvexClient(
                deploymentURL: try #require(URL(string: "https://deleted-media.invalid")),
                encryption: encryption, tokenProvider: { nil }
            ),
            directoryURL: mediaDirectory
        )
        for mediaAssetID in cached {
            let key = try #require(MediaReadContext(.memory).cacheKey(for: mediaAssetID, encryption: encryption))
            await diskCache.store(Data("photo".utf8), for: key, encryption: encryption)
        }
    }

    func isCached(_ mediaAssetID: UUID) async -> Bool {
        guard let key = MediaReadContext(.memory).cacheKey(for: mediaAssetID, encryption: encryption) else {
            return false
        }
        return await diskCache.imageData(for: key) != nil
    }
}

struct NoProfilePhotoURLs: ProfilePhotoURLProviding {
    // swiftlint:disable:next async_without_await
    func signedProfilePhotoURL(for mediaAssetID: UUID?) async throws -> URL? { nil }
}
