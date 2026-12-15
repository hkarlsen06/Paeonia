import CoreGraphics
import Foundation
import PencilKit
import Testing
@testable import PaeoniaApp

extension WidgetCanvasSyncServiceTests {
    @Test func aFailedReadKeepsTheSamePublicationUntilTheFileCanBeRead() async throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = WidgetCanvasService(appGroupContainerURL: nil, canonicalDrawingURL: file, sharedDefaults: nil)
        let env = SyncEnvironment(store: store)
        defer { env.pendingStore.clearAll() }
        let original = try markForRetry(env)
        WidgetCanvasSyncService.clearPersistedState(defaults: env.defaults)

        // Reading a directory fails with a real non-missing Cocoa file error.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        await env.service.sync(identity: Self.identity())
        #expect(env.pendingStore.pendingSnapshot == original)
        try FileManager.default.removeItem(at: file)
        try PKDrawing().dataRepresentation().write(to: file)
        await env.service.sync(identity: Self.identity())
        #expect(env.pendingStore.pendingSnapshot == original)
        #expect(env.gateway.getCanvasStateCallCount == 0)
        #expect(env.uploadSpy.uploadedPayloads.isEmpty)
        #expect(WidgetCanvasSyncService.isAwaitingSync(defaults: env.defaults))

        try env.downloadedData.write(to: file)
        await env.service.sync(identity: Self.identity())
        #expect(env.uploadSpy.uploadedPayloads.map(\.publicationID) == [original.publicationID])
        #expect(!env.pendingStore.hasPending)
        #expect(env.gateway.getCanvasStateCallCount == 1)
    }

    @Test func onlyAConfirmedMissingFileReleasesAnOrphanedMarker() async throws {
        let missing = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let store = WidgetCanvasService(appGroupContainerURL: nil, canonicalDrawingURL: missing, sharedDefaults: nil)
        let env = SyncEnvironment(store: store)
        defer { env.pendingStore.clearAll() }
        _ = try markForRetry(env)
        await env.service.sync(identity: Self.identity())
        #expect(!env.pendingStore.hasPending)
        #expect(env.uploadSpy.uploadedPayloads.isEmpty)
        #expect(env.gateway.getCanvasStateCallCount == 1)
    }

    @Test func aLockedOrUndecodableDrawingCannotBeReplaced() async throws {
        let env = SyncEnvironment(downloadedData: Data("not a drawing".utf8))
        defer { env.pendingStore.clearAll() }
        let original = try markForRetry(env)
        env.localStore.retryRead = { throw CocoaError(.fileReadNoPermission) }
        await env.service.sync(identity: Self.identity())
        #expect(env.pendingStore.pendingSnapshot == original)
        env.localStore.retryRead = nil
        env.localStore.savedDrawingData = env.downloadedData
        await env.service.sync(identity: Self.identity())
        #expect(env.pendingStore.pendingSnapshot == original)
        #expect(env.uploadSpy.uploadedPayloads.isEmpty)
        #expect(env.gateway.getCanvasStateCallCount == 0)
    }

    @Test func aNewerPublicationWinsWhileItsPredecessorIsBeingRead() async throws {
        let env = SyncEnvironment()
        defer { env.pendingStore.clearAll() }
        _ = try markForRetry(env)
        let gate = SyncSuspendingDownloaderSpy(data: env.downloadedData)
        env.localStore.retryRead = { await gate.download(from: .temporaryDirectory) }
        async let sync: Void = env.service.sync(identity: Self.identity())
        await gate.waitUntilDownloadStarted()
        let replacement = try markForRetry(env)
        await gate.resume()
        await sync
        #expect(env.pendingStore.pendingSnapshot == replacement)
        #expect(env.uploadSpy.uploadedPayloads.isEmpty)
        #expect(env.gateway.getCanvasStateCallCount == 0)
    }

    @Test func privacyHideWhileReadingPreventsAnOldMissingFileResultClearingTheMarker() async throws {
        let env = SyncEnvironment()
        defer { env.pendingStore.clearAll() }
        let original = try markForRetry(env)
        let gate = SyncSuspendingDownloaderSpy(data: env.downloadedData)
        env.localStore.retryRead = {
            _ = await gate.download(from: .temporaryDirectory)
            return nil
        }
        async let sync: Void = env.service.sync(identity: Self.identity())
        await gate.waitUntilDownloadStarted()
        async let hide: Void = env.service.hideForPrivacy()
        await gate.waitUntilDownloadCancelled()
        await gate.resume()
        await sync
        await hide
        #expect(env.pendingStore.pendingSnapshot == original)
        #expect(env.uploadSpy.uploadedPayloads.isEmpty)
        #expect(env.gateway.getCanvasStateCallCount == 0)
    }

    @Test func stagedDrawingRetainsItsMarkerUntilTheFirstSaveSettles() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = SyncSuspendingDownloaderSpy(data: Data())
        let store = WidgetCanvasService(
            appGroupContainerURL: directory, canonicalDrawingURL: directory.appending(path: "drawing"),
            rasterizer: DelayedFailure(gate: gate), sharedDefaults: nil
        )
        let env = SyncEnvironment(store: store)
        defer { env.pendingStore.clearAll() }
        let original = try markForRetry(env)
        let save = Task {
            try await store.saveDescribedDrawing(
                env.downloadedData, canvasSize: CGSize(width: 320, height: 320), authorName: nil, createdAt: .now,
                revisionID: nil, accessibilityText: nil, publicationID: original.publicationID
            )
        }
        await gate.waitUntilDownloadStarted()
        await env.service.sync(identity: Self.identity())
        await gate.resume()
        await #expect(throws: WidgetCanvasError.persistenceFailed) { try await save.value }
        #expect(env.pendingStore.pendingSnapshot == original)
        #expect(env.gateway.getCanvasStateCallCount == 0)
        #expect(try await store.readDrawingForRetry() == nil)
    }

    private struct DelayedFailure: WidgetDrawingRasterizing {
        let gate: SyncSuspendingDownloaderSpy
        func renderPNG(fromDrawingData: Data, canvasSide: CGFloat, pixelWidth: CGFloat) async -> Data? {
            _ = await gate.download(from: .temporaryDirectory)
            return nil
        }
    }

    private func markForRetry(_ env: SyncEnvironment) throws -> WidgetPendingUploadSnapshot {
        try env.pendingStore.markPending(
            Self.uploadPayload(for: env.downloadedData),
            contentHash: WidgetCanvasUploadService.sha256Hex(of: env.downloadedData),
            at: Date(timeIntervalSince1970: 0)
        )
        return try #require(env.pendingStore.pendingSnapshot)
    }
}
