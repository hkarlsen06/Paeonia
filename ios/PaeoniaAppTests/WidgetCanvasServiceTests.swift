import Foundation
import PencilKit
import Testing
import UIKit
@testable import PaeoniaApp

struct WidgetCanvasServiceTests {
    @Test func saveWritesCanonicalDrawingPreviewsAndPayload() async throws {
        let environment = WidgetCanvasTestEnvironment()
        let service = environment.makeService(rasterizer: WidgetDrawingRasterizer())
        let drawing = makeNonEmptyDrawing()

        try await service.saveDrawing(
            drawing.dataRepresentation(),
            canvasSize: CGSize(width: 300, height: 300),
            authorName: "Hjalmar",
            createdAt: Date()
        )

        // Canonical drawing persisted locally.
        #expect(FileManager.default.fileExists(atPath: environment.canonicalURL.path))

        // Payload references the rendered previews.
        let payload = try environment.decodePayload()
        #expect(payload.privacyMode == .normal)
        #expect(!payload.isRedacted)
        #expect(payload.authorName == "Hjalmar")
        let smallPreviewPath = try #require(payload.previews["systemSmall"])
        let largePreviewPath = try #require(payload.previews["systemLarge"])
        #expect(FileManager.default.fileExists(atPath: environment.url(relativePath: smallPreviewPath).path))
        #expect(FileManager.default.fileExists(atPath: environment.url(relativePath: largePreviewPath).path))

        #expect(environment.reloader.reloadCount == 1)
    }

    @Test func secondSavePublishesNewURLsAndRetainsPriorTimelineFiles() async throws {
        let environment = WidgetCanvasTestEnvironment()
        let service = environment.makeService()

        try await service.saveDrawing(
            makeNonEmptyDrawing().dataRepresentation(),
            canvasSize: CGSize(width: 300, height: 300),
            authorName: "Hjalmar",
            createdAt: Date()
        )
        let firstPayload = try environment.decodePayload()
        let firstPaths = Set(firstPayload.previews.values)

        try await service.saveDrawing(
            makeNonEmptyDrawing(offset: 18).dataRepresentation(),
            canvasSize: CGSize(width: 300, height: 300),
            authorName: "Partner",
            createdAt: Date()
        )
        let secondPayload = try environment.decodePayload()
        let secondPaths = Set(secondPayload.previews.values)

        #expect(firstPaths.isDisjoint(with: secondPaths))
        #expect(secondPaths.allSatisfy {
            FileManager.default.fileExists(atPath: environment.url(relativePath: $0).path)
        })
        #expect(firstPaths.allSatisfy {
            FileManager.default.fileExists(atPath: environment.url(relativePath: $0).path)
        })
        #expect(environment.previewFiles.count == 4)
        #expect(environment.reloader.reloadCount == 2)
    }

    @Test func laterSaveCleansExpiredUnreferencedTimelineFiles() async throws {
        let environment = WidgetCanvasTestEnvironment()
        let service = environment.makeService()

        try await service.saveDrawing(
            makeNonEmptyDrawing().dataRepresentation(),
            canvasSize: CGSize(width: 300, height: 300),
            authorName: "Hjalmar",
            createdAt: Date()
        )
        let firstPayload = try environment.decodePayload()
        let firstPaths = Set(firstPayload.previews.values)
        let expiredModificationDate = Date().addingTimeInterval(-25 * 60 * 60)
        for path in firstPaths {
            try FileManager.default.setAttributes(
                [.modificationDate: expiredModificationDate],
                ofItemAtPath: environment.url(relativePath: path).path
            )
        }

        try await service.saveDrawing(
            makeNonEmptyDrawing(offset: 18).dataRepresentation(),
            canvasSize: CGSize(width: 300, height: 300),
            authorName: "Partner",
            createdAt: Date()
        )
        let secondPaths = Set(try environment.decodePayload().previews.values)

        #expect(firstPaths.allSatisfy {
            !FileManager.default.fileExists(atPath: environment.url(relativePath: $0).path)
        })
        #expect(secondPaths.allSatisfy {
            FileManager.default.fileExists(atPath: environment.url(relativePath: $0).path)
        })
        #expect(environment.previewFiles.count == 2)
    }

    @Test func partialPreviewFailurePreservesPriorPayloadAndCleansStagedFiles() async throws {
        let environment = WidgetCanvasTestEnvironment()
        let liveService = environment.makeService()
        try await liveService.saveDrawing(
            makeNonEmptyDrawing().dataRepresentation(),
            canvasSize: CGSize(width: 300, height: 300),
            authorName: "Hjalmar",
            createdAt: Date()
        )
        let priorPayload = try environment.decodePayload()
        let priorPaths = Set(priorPayload.previews.values)
        let priorCanonicalDrawing = try Data(contentsOf: environment.canonicalURL)

        let partialService = environment.makeService(rasterizer: PartialWidgetRasterizer())
        await #expect(throws: WidgetCanvasError.persistenceFailed) {
            try await partialService.saveDrawing(
                makeNonEmptyDrawing(offset: 24).dataRepresentation(),
                canvasSize: CGSize(width: 300, height: 300),
                authorName: "Partner",
                createdAt: Date()
            )
        }

        #expect(try environment.decodePayload() == priorPayload)
        #expect(try Data(contentsOf: environment.canonicalURL) == priorCanonicalDrawing)
        #expect(priorPaths.allSatisfy {
            FileManager.default.fileExists(atPath: environment.url(relativePath: $0).path)
        })
        let priorFileNames = Set(priorPaths.map { URL(fileURLWithPath: $0).lastPathComponent })
        #expect(Set(environment.previewFiles.map(\.lastPathComponent)) == priorFileNames)
        #expect(environment.reloader.reloadCount == 1)
    }

    @MainActor
    @Test func overlappingSavePublishesOnlyLatestStartedDrawing() async throws {
        let environment = WidgetCanvasTestEnvironment()
        let rasterizer = SuspendingFirstWidgetRasterizer()
        let service = environment.makeService(rasterizer: rasterizer)
        let firstData = makeNonEmptyDrawing().dataRepresentation()
        let latestData = makeNonEmptyDrawing(offset: 32).dataRepresentation()

        let firstSave = Task { @MainActor in
            do {
                try await service.saveDrawing(
                    firstData,
                    canvasSize: CGSize(width: 300, height: 300),
                    authorName: "First",
                    createdAt: Date(timeIntervalSinceReferenceDate: 1)
                )
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        await rasterizer.waitUntilFirstRenderStarts()

        try await service.saveDrawing(
            latestData,
            canvasSize: CGSize(width: 300, height: 300),
            authorName: "Latest",
            createdAt: Date(timeIntervalSinceReferenceDate: 2)
        )
        rasterizer.resumeFirstRender()

        #expect(await firstSave.value)
        let payload = try environment.decodePayload()
        #expect(payload.authorName == "Latest")
        #expect(await service.loadSavedDrawing() == latestData)
        #expect(environment.reloader.reloadCount == 1)
        #expect(environment.previewFiles.count == 2)
    }

    @Test func saveRejectsUndecodableData() async {
        let environment = WidgetCanvasTestEnvironment()
        let service = environment.makeService()

        await #expect(throws: WidgetCanvasError.invalidDrawingData) {
            try await service.saveDrawing(
                Data([0x00, 0x01, 0x02]),
                canvasSize: CGSize(width: 300, height: 300),
                authorName: nil,
                createdAt: Date()
            )
        }

        #expect(!FileManager.default.fileExists(atPath: environment.canonicalURL.path))
        #expect(environment.reloader.reloadCount == 0)
    }

    func makeNonEmptyDrawing(offset: CGFloat = 0) -> PKDrawing {
        let point = PKStrokePoint(
            location: CGPoint(x: 40 + offset, y: 40 + offset),
            timeOffset: 0,
            size: CGSize(width: 8, height: 8),
            opacity: 1,
            force: 1,
            azimuth: 0,
            altitude: 0
        )
        let secondPoint = PKStrokePoint(
            location: CGPoint(x: 220 + offset, y: 220 + offset),
            timeOffset: 0.1,
            size: CGSize(width: 8, height: 8),
            opacity: 1,
            force: 1,
            azimuth: 0,
            altitude: 0
        )
        let path = PKStrokePath(controlPoints: [point, secondPoint], creationDate: Date())
        let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: path)
        return PKDrawing(strokes: [stroke])
    }
}

final class WidgetReloaderSpy: WidgetTimelineReloading, @unchecked Sendable {
    private(set) var reloadCount = 0

    // `reloadWidget()` is async by protocol; the spy just records a call.
    // swiftlint:disable:next async_without_await
    func reloadWidget() async {
        reloadCount += 1
    }
}

struct WidgetCanvasTestEnvironment {
    let containerURL: URL
    let canonicalURL: URL
    let reloader = WidgetReloaderSpy()

    init() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("WidgetCanvasServiceTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        containerURL = base.appendingPathComponent("AppGroup", isDirectory: true)
        canonicalURL = base
            .appendingPathComponent("Canonical", isDirectory: true)
            .appendingPathComponent("current.pkdrawing")
        try? FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
    }

    func makeService(
        rasterizer: any WidgetDrawingRasterizing = StubWidgetRasterizer(),
        sharedDefaults: UserDefaults? = UserDefaults(suiteName: PaeoniaAppGroup.identifier)
    ) -> WidgetCanvasService {
        WidgetCanvasService(
            appGroupContainerURL: containerURL,
            canonicalDrawingURL: canonicalURL,
            rasterizer: rasterizer,
            reloader: reloader,
            sharedDefaults: sharedDefaults
        )
    }

    var payloadURL: URL {
        containerURL.appendingPathComponent("Widget/current.json")
    }

    func url(relativePath: String) -> URL {
        containerURL.appendingPathComponent(relativePath)
    }

    var previewFiles: [URL] {
        let previewsURL = containerURL.appendingPathComponent("Widget/previews", isDirectory: true)
        return (try? FileManager.default.contentsOfDirectory(
            at: previewsURL,
            includingPropertiesForKeys: nil
        )) ?? []
    }

    func decodePayload() throws -> WidgetSharePayload {
        let data = try WidgetProjection.read(payloadURL, in: containerURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(WidgetSharePayload.self, from: data)
    }

    func loadedDrawingIsNil(_ service: WidgetCanvasService) async -> Bool {
        await service.loadSavedDrawing() == nil
    }
}

/// Avoids PencilKit's Metal renderer in tests that only exercise persistence,
/// metadata, or live-feed logic; parallel `PKDrawing.image` calls can drop the
/// `SimMetalHost` XPC connection on headless CI simulators.
nonisolated struct StubWidgetRasterizer: WidgetDrawingRasterizing {
    func renderPNG(
        fromDrawingData drawingData: Data,
        canvasSide: CGFloat,
        pixelWidth: CGFloat
    ) -> Data? {
        guard canvasSide > 0, pixelWidth > 0, (try? PKDrawing(data: drawingData)) != nil else {
            return nil
        }
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }
}

private struct PartialWidgetRasterizer: WidgetDrawingRasterizing {
    @MainActor
    func renderPNG(
        fromDrawingData _: Data,
        canvasSide _: CGFloat,
        pixelWidth: CGFloat
    ) async -> Data? {
        await Task.yield()
        return pixelWidth < 800 ? Data([0x01]) : nil
    }
}

@MainActor
private final class SuspendingFirstWidgetRasterizer: WidgetDrawingRasterizing {
    private var shouldSuspendNextRender = true
    private var didStartFirstRender = false
    private var firstRenderContinuation: CheckedContinuation<Void, Never>?
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    @MainActor
    func renderPNG(
        fromDrawingData _: Data,
        canvasSide _: CGFloat,
        pixelWidth _: CGFloat
    ) async -> Data? {
        if shouldSuspendNextRender {
            shouldSuspendNextRender = false
            didStartFirstRender = true
            let waiters = startWaiters
            startWaiters.removeAll()
            waiters.forEach { $0.resume() }
            await withCheckedContinuation { continuation in
                firstRenderContinuation = continuation
            }
        }
        return Data([0x01])
    }

    func waitUntilFirstRenderStarts() async {
        guard !didStartFirstRender else {
            return
        }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func resumeFirstRender() {
        firstRenderContinuation?.resume()
        firstRenderContinuation = nil
    }
}

extension WidgetCanvasService {
    func saveDrawing(_ drawingData: Data, canvasSize: CGSize, authorName: String?, createdAt: Date) async throws {
        try await saveDescribedDrawing(
            drawingData, canvasSize: canvasSize, authorName: authorName, createdAt: createdAt,
            revisionID: nil, accessibilityText: nil, publicationID: UUID()
        )
    }
}
