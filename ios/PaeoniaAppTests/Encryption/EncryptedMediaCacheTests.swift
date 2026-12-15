import Foundation
import Testing
@testable import PaeoniaApp

struct EncryptedMediaCacheTests {
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func storyServiceBindsEachWarmPhotoToTheRequestAndAccount() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let stub = try MediaUploadStub()
        let bytes = try EncryptedMediaTests.photo()
        let (asset, context) = try await upload(bytes, stub: stub)
        let service = MemoryMediaImageService(
            client: try stub.makeClient(as: stub.bob), directoryURL: directory, fetchFile: Self.fetch(stub)
        )
        #expect(await service.imageData(for: asset, context: context) == bytes)
        let requests = stub.requestLabels
        #expect(await service.imageData(for: asset, context: context) == bytes)
        #expect(stub.requestLabels == requests)
        let wrong: [MediaReadContext] = [
            .init(.memory), .init(.letter), .init(.widgetPhoto),
            .init(.story, parentID: UUID(), authorID: stub.ownerUserID),
            .init(.story, parentID: context.parentID, authorID: try stub.bob.requireIdentity().userID)
        ]
        for other in wrong {
            #expect(await service.imageData(for: asset, context: other) == nil)
        }
        let anotherAccount = MemoryMediaImageService(
            client: try stub.makeClient(), directoryURL: directory,
            fetchFile: { _ in throw URLError(.notConnectedToInternet) }
        )
        #expect(await anotherAccount.imageData(for: asset, context: context) == nil)
        stub.bob.lock()
        #expect(await service.imageData(for: asset, context: context) == nil)
        await service.evict(mediaAssetIDs: [asset])
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func storyVideoUsesTheSameScopeForPlaybackAndItsPoster() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let stub = try MediaUploadStub()
        let movie = try Self.media(Self.video)
        let (asset, context) = try await upload(movie, stub: stub, durationMs: 500)
        let cache = VideoFileCache(
            client: try stub.makeClient(as: stub.bob), directoryURL: directory, fetchFile: Self.fetch(stub)
        )
        let file = try await cache.fileURL(for: asset, context: context)
        #expect(try Data(contentsOf: file) == movie)
        let requests = stub.requestLabels
        #expect(try await cache.fileURL(for: asset, context: context, priority: .playback) == file)
        #expect(stub.requestLabels == requests)
        for wrong in [MediaReadContext(.chat), .init(.memory), .init(.story, parentID: UUID())] {
            await #expect(throws: ContentProtectionError.wrongContext) {
                try await cache.fileURL(for: asset, context: wrong)
            }
        }
        let anotherAccount = VideoFileCache(
            client: try stub.makeClient(), directoryURL: directory,
            fetchFile: { _ in throw URLError(.notConnectedToInternet) }
        )
        await #expect(throws: URLError.self) { try await anotherAccount.fileURL(for: asset, context: context) }
        stub.bob.lock()
        await #expect(throws: ContentProtectionError.locked) { try await cache.fileURL(for: asset, context: context) }
        await cache.evict(mediaAssetIDs: [asset])
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aSignedDurationThatDisagreesWithTheMovieNeverEntersTheCache() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let stub = try MediaUploadStub()
        let (asset, context) = try await upload(Self.media(Self.video), stub: stub, durationMs: 15_000)
        let cache = VideoFileCache(
            client: try stub.makeClient(as: stub.bob), directoryURL: directory, fetchFile: Self.fetch(stub)
        )
        await #expect(throws: ContentProtectionError.malformed) {
            try await cache.fileURL(for: asset, context: context)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func actualPlaybackMustFitTheStoryLimitEvenWithinMetadataTolerance() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let stub = try MediaUploadStub()
        // Stretch our two-frame fixture to 60.25 s. Its movie timescale is 1000 and the track is 16384.
        var file = try Self.media(Self.video)
        for (atom, offset, value) in [
            ("mvhd", 20, 60_250), ("tkhd", 24, 60_250), ("elst", 12, 60_250),
            ("mdhd", 20, 987_136), ("stts", 16, 493_568)
        ] {
            let start = try #require(file.range(of: Data(atom.utf8))?.lowerBound)
            let bytes = withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
            file.replaceSubrange((start + offset)..<(start + offset + 4), with: bytes)
        }
        let (asset, context) = try await upload(file, stub: stub, durationMs: 60_000)
        let cache = VideoFileCache(
            client: try stub.makeClient(as: stub.bob), directoryURL: directory, fetchFile: Self.fetch(stub)
        )
        await #expect(throws: ContentProtectionError.malformed) {
            try await cache.fileURL(for: asset, context: context)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    static func voice() throws -> Data {
        try media(audio)
    }

    @Test func voicePlaybackChecksTheActualAudioBeforeReleasingIt() throws {
        let audio = try Self.voice()
        try EncryptedMediaPlayback.validateVoice(audio, durationMs: 500)
        #expect(throws: ContentProtectionError.malformed) {
            try EncryptedMediaPlayback.validateVoice(audio, durationMs: 42_000)
        }
        #expect(throws: ContentProtectionError.malformed) {
            try EncryptedMediaPlayback.validateVoice(MediaUploadStub.recording, durationMs: 500)
        }
    }

    @Test func profileCachesDoNotCrossReadersOrOwners() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let stub = try MediaUploadStub()
        let bytes = try EncryptedMediaTests.photo()
        let client = try stub.makeClient()
        let upload = MediaUpload(
            parentKind: "profile_photo", parentID: stub.ownerUserID, purpose: "profile_photo",
            mediaType: "image", mimeType: "image/jpeg", fileExtension: "jpg", width: 20, height: 10
        )
        let asset = try await MediaUploader(client: client).upload(
            bytes, as: upload, reserveOperation: .init(clientID: UUID(), clientSequence: 1),
            finalizeOperation: .init(clientID: UUID(), clientSequence: 2)
        )
        let disk = FileProfilePhotoImageCache(directoryURL: directory, encryption: stub.alice)
        let service = ProfilePhotoImageService(
            cache: disk, urlProvider: ProfilePhotoURLService(client: client), downloader: Download(stub: stub)
        )
        #expect(await service.profilePhotoData(for: asset, ownerID: stub.ownerUserID) == bytes)
        let requests = stub.requestLabels
        #expect(await service.profilePhotoData(for: asset, ownerID: stub.ownerUserID) == bytes)
        #expect(stub.requestLabels == requests)
        let partnerID = try stub.bob.requireIdentity().userID
        #expect(await service.profilePhotoData(for: asset, ownerID: partnerID) == nil)
        let other = FileProfilePhotoImageCache(directoryURL: directory, encryption: stub.bob)
        #expect(await other.profilePhotoData(for: asset, ownerID: stub.ownerUserID) == nil)
        #expect(await disk.profilePhotoData(for: asset) == nil)
        try await disk.storeProfilePhotoData(bytes, for: asset)
        #expect(await disk.profilePhotoData(for: asset) == bytes)
        #expect(await other.profilePhotoData(for: asset) == nil)
        stub.alice.lock()
        #expect(await service.profilePhotoData(for: asset, ownerID: stub.ownerUserID) == nil)
        #expect(await disk.profilePhotoData(for: asset) == nil)
        await service.evict(mediaAssetIDs: [asset])
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func aChatPhotoCannotSatisfyADifferentMessageOrDailyAnswerFromDisk() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let stub = try MediaUploadStub()
        let bytes = try EncryptedMediaTests.photo()
        let messageID = UUID()
        let sender = LiveDailyAnswerMediaUploadService(
            client: try stub.makeClient(), reservedParentKind: "thread_message_media"
        )
        let asset = try await sender.uploadMedia(
            .init(data: bytes, purpose: .threadPhoto, mimeType: "image/jpeg", fileExtension: "jpg",
                  width: 20, height: 10),
            answerID: messageID, coupleID: stub.coupleID,
            reserveOperation: .init(clientID: UUID(), clientSequence: 1),
            finalizeOperation: .init(clientID: UUID(), clientSequence: 2)
        )
        let service = DailyAnswerMediaImageService(
            client: try stub.makeClient(as: stub.bob), directoryURL: directory, fetchFile: Self.fetch(stub)
        )
        let context = MediaReadContext(.chat, parentID: messageID, authorID: stub.ownerUserID)
        #expect(await service.imageData(for: asset, context: context) == bytes)
        let calls = stub.requestLabels
        #expect(await service.imageData(for: asset, context: context) == bytes)
        #expect(stub.requestLabels == calls)
        let wrong: [MediaReadContext] = [
            .init(.daily, parentID: messageID), .init(.voice, parentID: messageID), .init(.chat, parentID: UUID())
        ]
        for use in wrong { #expect(await service.imageData(for: asset, context: use) == nil) }
        let other = DailyAnswerMediaImageService(
            client: try stub.makeClient(), directoryURL: directory,
            fetchFile: { _ in throw URLError(.notConnectedToInternet) }
        )
        #expect(await other.imageData(for: asset, context: context) == nil)
        stub.bob.lock()
        #expect(await service.imageData(for: asset, context: context) == nil)
        await service.evict(mediaAssetIDs: [asset])
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    private nonisolated struct Download: ProfilePhotoDataDownloading {
        let stub: MediaUploadStub
        func download(from _: URL) throws -> ProfilePhotoDownload {
            try ProfilePhotoDownload(data: #require(stub.uploadedBody), statusCode: 200)
        }
    }

    private func upload(
        _ bytes: Data, stub: MediaUploadStub, durationMs: Int? = nil
    ) async throws -> (UUID, MediaReadContext) {
        let uploader = LiveMemoryMediaUploadService(client: try stub.makeClient(), isSignedIn: { true })
        let id = UUID()
        let photo = durationMs == nil
        let media = MemoryUploadMedia(
            data: bytes, purpose: .story, mimeType: photo ? "image/jpeg" : "video/mp4",
            fileExtension: photo ? "jpg" : "mp4", width: photo ? 20 : 32, height: photo ? 10 : 16,
            durationMs: durationMs, mediaAssetID: UUID()
        )
        let result = try await uploader.uploadMedia(
            media, memoryMediaID: id, coupleID: stub.coupleID,
            reserveOperation: .init(clientID: UUID(), clientSequence: 1),
            finalizeOperation: .init(clientID: UUID(), clientSequence: 2)
        )
        return (result.mediaAssetID, .init(.story, parentID: id, authorID: stub.ownerUserID))
    }

    private static func fetch(_ stub: MediaUploadStub) -> EncryptedMediaDownload.FetchFile {
        { request in
            let url = try #require(request.url)
            let bytes = try #require(stub.uploadedBody)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
            try bytes.write(to: file)
            return (file, response)
        }
    }

    private static func media(_ base64: String) throws -> Data {
        try #require(Data(base64Encoded: base64, options: .ignoreUnknownCharacters))
    }

    // Two generated blue 32 x 16 H.264 frames and half a second of mono AAC silence.
    private static let video = """
    AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAMGbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAAfQAAQAAAQAA
    AAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAA
    AlV0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAAfQAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAA
    AAAAAAAAAAAAAABAAAAAACAAAAAQAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAAH0AAAAAAABAAAAAAHNbWRpYQAAACBtZGhk
    AAAAAAAAAAAAAAAAAABAAAAAIABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAABeG1p
    bmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAThzdGJsAAAAuHN0c2QA
    AAAAAAAAAQAAAKhhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAACAAEABIAAAASAAAAAAAAAABDExhdmMgbGlieDI2NAAAAAAA
    AAAAAAAAAAAAAAAAAAAAGP//AAAALmF2Y0MBQsAK/+EAFmdCwArZC7ARAAADAAEAAAMACA8SJkgBAAVoy4PLIAAAABBwYXNwAAAA
    AQAAAAEAAAAUYnRydAAAAAAAAAIwAAAAAAAAABhzdHRzAAAAAAAAAAEAAAACAAAQAAAAABRzdHNzAAAAAAAAAAEAAAABAAAAHHN0
    c2MAAAAAAAAAAQAAAAEAAAACAAAAAQAAABxzdHN6AAAAAAAAAAAAAAACAAAAGQAAAAoAAAAUc3RjbwAAAAAAAAABAAADNgAAAD11
    ZHRhAAAANW1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAACGlsc3QAAAAIZnJlZQAAACttZGF0AAAA
    FWWIhAR8RigADEjHAAFtaOAAIfMngAAAAAZBmjgIe4A=
    """
    private static let audio = """
    AAAAHGZ0eXBNNEEgAAACAE00QSBpc29taXNvMgAAAzJtb292AAAAbG12aGQAAAAAAAAAAAAAAAAAAKxEAABWIgABAAABAAAAAAAA
    AAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAACgXRy
    YWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAABWIgAAAAAAAAAAAAAAAQEAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAA
    AAAAAAAAAEAAAAAAAAAAAAAAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAAViIAAAQAAAEAAAAAAfltZGlhAAAAIG1kaGQAAAAA
    AAAAAAAAAAAAAKxEAABaIlXEAAAAAAAtaGRscgAAAAAAAAAAc291bgAAAAAAAAAAAAAAAFNvdW5kSGFuZGxlcgAAAAGkbWluZgAA
    ABBzbWhkAAAAAAAAAAAAAAAkZGluZgAAABxkcmVmAAAAAAAAAAEAAAAMdXJsIAAAAAEAAAFoc3RibAAAAGpzdHNkAAAAAAAAAAEA
    AABabXA0YQAAAAAAAAABAAAAAAAAAAAAAQAQAAAAAKxEAAAAAAA2ZXNkcwAAAAADgICAJQABAASAgIAXQBUAAAAAAQ2IAAAGZAWA
    gIAFEghW5QAGgICAAQIAAAAgc3R0cwAAAAAAAAACAAAAFgAABAAAAAABAAACIgAAABxzdHNjAAAAAAAAAAEAAAABAAAAFwAAAAEA
    AABwc3RzegAAAAAAAAAAAAAAFwAAABMAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAE
    AAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAAFHN0Y28AAAAAAAAAAQAAA14AAAAac2dwZAEAAAByb2xsAAAA
    AgAAAAH//wAAABxzYmdwAAAAAHJvbGwAAAABAAAAFwAAAAEAAAA9dWR0YQAAADVtZXRhAAAAAAAAACFoZGxyAAAAAAAAAABtZGly
    YXBwbAAAAAAAAAAAAAAAAAhpbHN0AAAACGZyZWUAAABzbWRhdNwATGF2YzYzLjEuMTAxAAIwQA4BGCAHARggBwEYIAcBGCAHARgg
    BwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAH
    """
}
