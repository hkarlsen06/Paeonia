import CoreGraphics
import Foundation
import PencilKit
@testable import PaeoniaApp

extension WidgetCanvasSyncServiceTests {
    static let revisionCreatedAt = Date(timeIntervalSince1970: 1_700_000_000)

    static func state(authorUserID: UUID, canvasSide: Double) -> WidgetCanvasState {
        WidgetCanvasState(
            canvasID: UUID(),
            activeRevisionID: UUID(),
            activeRevisionAuthorUserID: authorUserID,
            payloadMediaAssetID: UUID(),
            bounds: WidgetDrawingBounds(x: 0, y: 0, width: 100, height: 100, canvasSide: canvasSide),
            revisionCreatedAt: revisionCreatedAt
        )
    }

    static func identity() -> WidgetSyncIdentity {
        WidgetSyncIdentity(currentUserID: UUID(), currentDisplayName: "Me", partnerDisplayName: "Partner")
    }

    static func uploadPayload(for data: Data) -> WidgetDrawingUploadPayload {
        WidgetDrawingUploadPayload(
            drawingData: data,
            canvasSide: 320,
            strokeCount: 1,
            pointCount: 1,
            bounds: CGRect(x: 0, y: 0, width: 100, height: 100)
        )
    }
}

actor SyncSuspendingDownloaderSpy {
    private let data: Data
    private var downloadContinuation: CheckedContinuation<Data, Never>?
    private var downloadStartWaiters: [CheckedContinuation<Void, Never>] = []
    private var didStartDownload = false
    private(set) var downloadCount = 0

    init(data: Data) {
        self.data = data
    }

    func download(from url: URL) async -> Data {
        downloadCount += 1
        if downloadCount > 1 {
            return data
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                downloadContinuation = continuation
                didStartDownload = true
                let waiters = downloadStartWaiters
                downloadStartWaiters.removeAll()
                waiters.forEach { $0.resume() }
            }
        } onCancel: {
            Task { await self.markDownloadCancelled() }
        }
    }

    func waitUntilDownloadStarted() async {
        guard !didStartDownload else {
            return
        }

        await withCheckedContinuation { continuation in
            downloadStartWaiters.append(continuation)
        }
    }

    /// Suspends until the in-flight download's task has been cancelled, so a test
    /// can order a privacy clear strictly before resuming the download.
    func waitUntilDownloadCancelled() async {
        guard !didObserveCancellation else {
            return
        }

        await withCheckedContinuation { continuation in
            cancellationWaiters.append(continuation)
        }
    }

    private var didObserveCancellation = false
    private var cancellationWaiters: [CheckedContinuation<Void, Never>] = []

    private func markDownloadCancelled() {
        didObserveCancellation = true
        let waiters = cancellationWaiters
        cancellationWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    func resume() {
        downloadContinuation?.resume(returning: data)
        downloadContinuation = nil
    }
}

extension SyncSuspendingDownloaderSpy: WidgetPayloadDownloading {}

extension SyncEnvironment {
    static func makeDrawing() -> PKDrawing {
        let point = PKStrokePoint(
            location: CGPoint(x: 10, y: 10),
            timeOffset: 0,
            size: CGSize(width: 4, height: 4),
            opacity: 1,
            force: 1,
            azimuth: 0,
            altitude: 0
        )
        let path = PKStrokePath(controlPoints: [point], creationDate: Date())
        return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: path)])
    }
}
