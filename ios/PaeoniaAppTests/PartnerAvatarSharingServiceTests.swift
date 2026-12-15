import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

struct PartnerAvatarSharingServiceTests {
    /// A small photo that decodes, since the service stages only a file it can read as an image.
    private static let photo = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
        UIColor.systemPink.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }

    private static let junk = Data([1, 2, 3])

    private static func makeContainer() -> (container: URL, avatar: URL) {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (container, container.appendingPathComponent(PaeoniaAppGroup.communicationPartnerAvatarPath))
    }

    @Test func partnerRemovingTheirPhotoRemovesTheStagedOne() async throws {
        let (container, fileURL) = Self.makeContainer()
        defer {
            try? WidgetProjectionKeychain.previews(in: container).remove()
            try? FileManager.default.removeItem(at: container)
        }
        let service = PartnerAvatarSharingService(
            imageProvider: StubPhotoProvider(data: Self.photo),
            containerURL: container
        )

        #expect(await service.cachePartnerAvatar(assetID: UUID()))
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        let key = WidgetProjectionKeychain.previews(in: container)
        #expect(key.group == "48ZSLD4RMP.no.paeonia.app")
        #expect(try UIImage(data: Data(contentsOf: fileURL)) == nil)
        #expect(try UIImage(data: WidgetProjection.read(fileURL, in: container)) != nil)
        #expect(await service.cachePartnerAvatar(assetID: nil))
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test func downloadFinishingAfterTheRemovalDoesNotBringThePhotoBack() async {
        let (container, fileURL) = Self.makeContainer()
        defer {
            try? WidgetProjectionKeychain.previews(in: container).remove()
            try? FileManager.default.removeItem(at: container)
        }
        let provider = SuspendedPhotoProvider()
        let service = PartnerAvatarSharingService(imageProvider: provider, containerURL: container)

        async let staging = service.cachePartnerAvatar(assetID: UUID())
        await provider.waitUntilRequested(1)
        await service.cachePartnerAvatar(assetID: nil)
        await provider.release(Self.photo, request: 0)
        _ = await staging

        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test func failedDownloadReportsThatItCanBeTriedAgain() async {
        let (container, _) = Self.makeContainer()
        let service = PartnerAvatarSharingService(
            imageProvider: StubPhotoProvider(data: nil),
            containerURL: container
        )

        #expect(await service.cachePartnerAvatar(assetID: UUID()) == false)
    }

    /// A file that does not decode stages nothing, and the older photo goes so it stops showing.
    @Test func aFileThatDoesNotDecodeRemovesTheOlderPhoto() async {
        let (container, fileURL) = Self.makeContainer()
        defer {
            try? WidgetProjectionKeychain.previews(in: container).remove()
            try? FileManager.default.removeItem(at: container)
        }
        let provider = SuspendedPhotoProvider()
        let service = PartnerAvatarSharingService(imageProvider: provider, containerURL: container)

        async let older = service.cachePartnerAvatar(assetID: UUID())
        await provider.waitUntilRequested(1)
        await provider.release(Self.photo, request: 0)
        #expect(await older)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        async let broken = service.cachePartnerAvatar(assetID: UUID())
        await provider.waitUntilRequested(2)
        await provider.release(Self.junk, request: 1)
        #expect(await broken)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    /// A file that does not decode and finishes after a newer request leaves the newer photo alone.
    @Test func aFileThatDoesNotDecodeAfterANewerRequestKeepsTheNewerPhoto() async {
        let (container, fileURL) = Self.makeContainer()
        defer {
            try? WidgetProjectionKeychain.previews(in: container).remove()
            try? FileManager.default.removeItem(at: container)
        }
        let provider = SuspendedPhotoProvider()
        let service = PartnerAvatarSharingService(imageProvider: provider, containerURL: container)

        async let broken = service.cachePartnerAvatar(assetID: UUID())
        await provider.waitUntilRequested(1)
        async let newer = service.cachePartnerAvatar(assetID: UUID())
        await provider.waitUntilRequested(2)
        await provider.release(Self.photo, request: 1)
        #expect(await newer)
        await provider.release(Self.junk, request: 0)
        _ = await broken

        #expect(FileManager.default.fileExists(atPath: fileURL.path))
    }
}

private struct StubPhotoProvider: ProfilePhotoImageProviding {
    let data: Data?

    func profilePhotoData(for _: UUID?, ownerID _: UUID?) async -> Data? {
        await Task.yield()
        return data
    }
}

/// Holds every download until the test releases it, so a test decides the order they finish in.
private actor SuspendedPhotoProvider: ProfilePhotoImageProviding {
    private var downloads: [CheckedContinuation<Data?, Never>?] = []
    private var requestWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func profilePhotoData(for _: UUID?, ownerID _: UUID?) async -> Data? {
        await withCheckedContinuation { continuation in
            downloads.append(continuation)
            let started = downloads.count
            requestWaiters.filter { $0.count <= started }.forEach { $0.continuation.resume() }
            requestWaiters.removeAll { $0.count <= started }
        }
    }

    /// Waits until `count` downloads have started.
    func waitUntilRequested(_ count: Int) async {
        guard downloads.count < count else {
            return
        }
        await withCheckedContinuation { requestWaiters.append((count, $0)) }
    }

    /// Finishes the download that started at `index`, counting from zero.
    func release(_ data: Data?, request index: Int) {
        downloads[index]?.resume(returning: data)
        downloads[index] = nil
    }
}
