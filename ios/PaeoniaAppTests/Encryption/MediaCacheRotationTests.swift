import CryptoKit
import Foundation
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import PaeoniaApp

nonisolated struct MediaCacheRotationTests {
    private let pair = EncryptionFixture.Pair()
    private let reader = PaeoniaEncryption.inMemory()
    private let other = PaeoniaEncryption.inMemory()
    private let asset = UUID()
    private let root = URL.temporaryDirectory.appending(
        path: "rotation-\(UUID().encryptionID)", directoryHint: .isDirectory
    )
    private let bytes = Data("synthetic media".utf8)

    init() {
        reader.install(pair.session(for: pair.alice))
        other.install(pair.session(for: pair.bob))
    }

    private func rotatedSession() -> EncryptionSession {
        let next = UUID()
        let previous = pair.session(for: pair.alice)
        return EncryptionSession(
            identity: EncryptionIdentity(
                userID: pair.alice.id, deviceID: pair.alice.device, coupleID: pair.couple,
                partnerID: pair.bob.id, epochID: next
            ),
            archiveID: previous.archiveID, archiveKey: previous.archiveKey, signingKey: previous.signingKey,
            archives: previous.archives, epochs: [pair.epoch: pair.shared, next: SymmetricKey(size: .bits256)],
            signers: previous.signers
        )
    }

    private func key(_ context: MediaReadContext, _ client: PaeoniaEncryption) throws -> MediaCacheKey {
        try #require(context.cacheKey(for: asset, encryption: client))
    }

    private func client(_ encryption: PaeoniaEncryption) throws -> PaeoniaConvexClient {
        PaeoniaConvexClient(
            deploymentURL: try #require(URL(string: "https://cache.invalid")),
            encryption: encryption, tokenProvider: { nil }
        )
    }

    private var directories: [URL] {
        ["memory", "daily", "videos", "profiles"].map { root.appending(path: $0, directoryHint: .isDirectory) }
    }

    private func seed(_ client: PaeoniaEncryption) async throws -> [URL] {
        let backend = try self.client(client)
        let memory = MemoryMediaImageDiskCache(directoryURL: directories[0])
        let daily = DailyAnswerMediaImageService(client: backend, directoryURL: directories[1])
        let videos = VideoFileCache(client: backend, directoryURL: directories[2])
        let profiles = FileProfilePhotoImageCache(directoryURL: directories[3], encryption: client)
        let file = root.appending(path: "outgoing.mp4")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try bytes.write(to: file)
        var paths: [URL] = []
        for context in [MediaReadContext(.memory), .init(.story), .init(.letter)] {
            let cacheKey = try key(context, client)
            await memory.store(bytes, for: cacheKey, encryption: client)
            paths.append(await memory.fileURL(for: cacheKey))
        }
        for context in [MediaReadContext(.daily), .init(.chat), .init(.voice)] {
            await daily.cacheImageData(bytes, for: asset, context: context)
            paths.append(directories[1].appending(path: try key(context, client).name))
        }
        await videos.store(file, for: asset, context: .init(.story), privacyGeneration: await videos.privacyGeneration)
        paths.append(directories[2].appending(path: try key(MediaReadContext(.story).video, client).name + ".mp4"))
        try await profiles.storeProfilePhotoData(bytes, for: asset)
        paths.append(directories[3].appending(path: try key(.init(.profile), client).name + ".jpg"))
        for path in paths {
            try #require(try Data(contentsOf: path) == bytes)
            #expect(!path.lastPathComponent.contains(pair.alice.id.encryptionID))
            #expect(!path.lastPathComponent.contains(pair.epoch.encryptionID))
        }
        return paths
    }

    @Test func rotationRemovesOnlyObsoleteCopiesForTheReaderAndRetainsHistory() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try await seed(reader)
        let binding = ContentBinding("message", object: asset.encryptionID, revision: asset.encryptionID)
        let signed = try reader.sealText("preserved history", for: binding)
        let unrelated = try await seed(other)
        let next = rotatedSession()
        reader.install(next)
        let fresh = try await seed(reader)
        MediaCacheRotation.sweep(next.identity, encryption: reader, directories: directories)
        #expect(old.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        for file in unrelated + fresh { #expect(try Data(contentsOf: file) == bytes) }
        #expect(try reader.openText(signed, for: binding, author: pair.alice.id) == "preserved history")
        #expect(try Data(contentsOf: root.appending(path: "outgoing.mp4")) == bytes)
        // Replaying the sweep after a restart must preserve all current copies.
        reader.installOffline(next)
        MediaCacheRotation.sweep(next.identity, encryption: reader, directories: directories)
        for file in unrelated + fresh { #expect(try Data(contentsOf: file) == bytes) }
    }

    @Test func anObsoleteSweepAndAStaleCallerCannotDeleteNewFilesOrWriteBackAfterRotation() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let obsolete = try reader.requireIdentity()
        let memory = MemoryMediaImageDiskCache(directoryURL: root)
        let photo = try key(.init(.memory), reader)
        let profiles = FileProfilePhotoImageCache(directoryURL: root, encryption: reader)
        let old = try #require(ProfilePhotoRequest.current(asset, ownerID: nil, encryption: reader))
        let videos = VideoFileCache(client: try client(reader), directoryURL: root)
        let generation = await videos.privacyGeneration
        let next = rotatedSession()
        reader.install(next)
        try await profiles.storeProfilePhotoData(bytes, for: asset)
        let stage = root.appending(path: "outbox.mp4")
        try bytes.write(to: stage)
        MediaCacheRotation.sweep(obsolete, encryption: reader, directories: [root])
        await #expect(throws: ContentProtectionError.revoked) { try await profiles.storePhoto(bytes, request: old) }
        try? await profiles.removePhoto(old)
        await memory.store(bytes, for: photo, encryption: reader)
        await videos.store(stage, for: asset, context: .init(.memory), privacyGeneration: generation)
        #expect(try Data(contentsOf: stage) == bytes)
        #expect(await profiles.profilePhotoData(for: asset) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
    }

    @Test func aWriteFinishingAfterTheSweepCleansOnlyItsOwnDestination() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let previous = try key(.init(.chat), reader)
        let destination = root.appending(path: previous.name)
        let next = rotatedSession()
        let another = root.appending(path: try key(.init(.chat), other).name)
        try bytes.write(to: another)
        #expect(throws: ContentProtectionError.revoked) {
            try MediaCacheRotation.publish(previous, to: destination, encryption: reader) {
                reader.install(next)
                MediaCacheRotation.sweep(next.identity, encryption: reader, directories: [root])
                try bytes.write(to: root.appending(path: key(.init(.chat), reader).name))
                try bytes.write(to: destination, options: .atomic)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(try Data(contentsOf: root.appending(path: key(.init(.chat), reader).name)) == bytes)
        #expect(try Data(contentsOf: another) == bytes)
    }
}

nonisolated extension MediaCacheRotationTests {
    @Test func aDelayedPosterCannotRepopulateAnObsoleteScopeOrTakeTheCurrentKey() throws {
        let cache = PurgeableImageCache(encryption: reader)
        let oldKey = try key(MediaReadContext(.story).video, reader).name
        let otherKey = try key(MediaReadContext(.story).video, other).name
        let old = cache.generation
        let poster = UIImage()
        let names = ["chat-video-\(oldKey)", "\(oldKey)-1080", "answer-\(oldKey)-128"]
        let keep = ["chat-video-\(otherKey)", "local-unsent-video"]
        for name in names + keep { cache.store(poster, forKey: name, generation: old) }
        for name in names + keep { try #require(cache.image(forKey: name) === poster) }
        let next = rotatedSession()
        reader.install(next)
        let fresh = try key(MediaReadContext(.story).video, reader)
        let updated = UIImage()
        cache.store(updated, forKey: fresh.name, generation: cache.generation)
        cache.removeObsolete(for: fresh.scope)
        for name in names {
            cache.store(poster, forKey: name, generation: old)
            #expect(cache.image(forKey: name) == nil)
        }
        cache.store(poster, forKey: fresh.name, generation: old)
        #expect(cache.image(forKey: fresh.name) === updated)
        for name in keep { #expect(cache.image(forKey: name) === poster) }
    }

    @Test func sweepSkipsHiddenUploadsDirectoriesLinksUnknownFilesAndOldUnattributableNames() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = directories[0]
        let old = try key(.init(.memory), reader)
        let name = old.name
        let folder = disk.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let protected = [
            disk.appending(path: "." + name + ".mp4"), disk.appending(path: name + ".upload"),
            disk.appending(path: asset.encryptionID + "." + old.id.encryptionID),
            disk.appending(path: "draft"), folder.appending(path: name),
        ]
        for file in protected { try bytes.write(to: file) }
        let link = disk.appending(path: name + ".jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: protected[0])
        let otherDirectory = root.appending(path: "uploads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: otherDirectory, withIntermediateDirectories: true)
        let upload = otherDirectory.appending(path: name)
        try bytes.write(to: upload)
        let linkedDirectory = root.appending(path: "alias", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: linkedDirectory, withDestinationURL: otherDirectory)
        let next = rotatedSession()
        reader.install(next)
        MediaCacheRotation.sweep(next.identity, encryption: reader, directories: [disk, linkedDirectory])
        for file in protected + [link, upload] { #expect(try Data(contentsOf: file) == bytes) }
    }
}

nonisolated extension MediaCacheRotationTests {
    @Test func drawingDownloadsRotateWithoutChangingOtherOwnersOrTheOriginalDrawingFolders() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileGameDrawingStore(directoryURL: root, encryption: reader)
        let unrelated = FileGameDrawingStore(directoryURL: root, encryption: other)
        let use = GameDrawingUse.corpseStrip(partID: UUID(), drawerID: pair.bob.id)
        let transfer = LiveGameDrawingTransfer(client: try client(reader))
        let second = LiveGameDrawingTransfer(client: try client(other))
        let old = try #require(GameDrawingDownload(asset, use: use, store: store, transfer: transfer))
        let kept = try #require(GameDrawingDownload(asset, use: use, store: unrelated, transfer: second))
        try #require(old.keep(bytes))
        try #require(kept.keep(bytes))
        try #require(old.cached() == bytes && kept.cached() == bytes)
        let downloads = root.appending(path: "downloads", directoryHint: .isDirectory)
        let original = try FileManager.default.contentsOfDirectory(atPath: downloads.path)
        try #require(original.count == 2)
        let originals = try seedOriginals(with: original)
        let next = rotatedSession()
        reader.install(next)
        let fresh = try #require(GameDrawingDownload(asset, use: use, store: store, transfer: transfer))
        #expect(!old.isCurrent && !old.keep(bytes) && old.cached() == nil)
        #expect(store.downloadedDrawing(mediaAssetID: old.cacheID) == nil)
        try #require(fresh.keep(Data([42])))
        MediaCacheRotation.sweep(next.identity, encryption: reader, directories: [downloads])
        #expect(kept.cached() == bytes)
        #expect(fresh.cached() == Data([42]))
        let remaining = try FileManager.default.contentsOfDirectory(atPath: downloads.path)
        #expect(remaining.count == 2 && !remaining.contains { $0.hasPrefix(old.cacheID.encryptionID) })
        for file in originals { #expect(try Data(contentsOf: file) == bytes) }
        // Even a return to exactly the same key cannot revive an interrupted write.
        reader.lock()
        reader.install(next)
        #expect(!fresh.isCurrent && !fresh.keep(bytes))
        #expect(store.downloadedDrawing(mediaAssetID: fresh.cacheID) == Data([42]))
    }

    private func seedOriginals(with names: [String]) throws -> [URL] {
        var files: [URL] = []
        for folder in ["drafts", "rescued", "snapshots", "publications"] {
            let other = root.appending(path: folder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            for name in names {
                let file = other.appending(path: name)
                try bytes.write(to: file)
                files.append(file)
            }
        }
        return files
    }
}
