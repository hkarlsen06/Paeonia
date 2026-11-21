import CoreGraphics
import Foundation
import PencilKit
import Testing
@testable import PaeoniaApp

@MainActor
struct WidgetCanvasSyncServiceTests {
    @Test func syncDownloadsActiveRevisionAndPublishesLocally() async throws {
        let env = SyncEnvironment()
        let partnerID = UUID()
        env.gateway.state = Self.state(authorUserID: partnerID, canvasSide: 280)
        env.gateway.signedURL = URL(string: "https://example.com/payload")

        await env.service.sync(identity: Self.identity())

        let save = try #require(env.localStore.savedCalls.first)
        #expect(env.localStore.savedCalls.count == 1)
        #expect(save.data == env.downloadedData)
        #expect(save.canvasSize.width == 280)
        #expect(save.authorName == "Partner")
        // The widget shows the author's draw time, not our sync time.
        #expect(save.createdAt == Self.revisionCreatedAt)
    }

    /// Home's tile shows no sample sketch for a cleared canvas until a sync has looked for the
    /// couple's drawing, even a sync that finds none. A sync the server refuses, as one a push
    /// starts before the couple is back, has not looked.
    @Test func aClearedCanvasAwaitsASyncThatReachesTheCouplesDrawing() async {
        let env = SyncEnvironment()
        let tile = HomeWidgetPreviewLoader(
            containerURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            defaults: env.defaults
        )
        #expect(!tile.load().isAwaitingSync)

        await env.service.clearForPrivacy()
        #expect(tile.load().isAwaitingSync)

        env.gateway.stateError = WidgetCanvasGatewayError.emptyResponse
        await env.service.sync(identity: Self.identity())
        #expect(tile.load().isAwaitingSync)

        env.gateway.stateError = nil
        await env.service.sync(identity: Self.identity())
        #expect(!tile.load().isAwaitingSync)
    }

    /// Downloading it again would not make it decode, so it costs one download.
    @Test func aRevisionWhoseDrawingDoesNotDecodeIsDownloadedOnce() async {
        let downloader = SyncDownloaderSpy(data: Data("not a drawing".utf8))
        let env = SyncEnvironment(downloader: downloader)
        env.gateway.state = Self.state(authorUserID: UUID(), canvasSide: 280)
        env.gateway.signedURL = URL(string: "https://example.com/payload")

        await env.service.sync(identity: Self.identity())
        await env.service.sync(identity: Self.identity())

        #expect(downloader.downloadCount == 1)
        #expect(env.localStore.savedCalls.isEmpty)
    }

    /// The partner's phone chose the side, and the previews size their bitmap from it.
    @Test func aCanvasSideOutOfRangeDecodesInsideIt() throws {
        func side(_ json: String) throws -> Double {
            let bounds = #"{"x":0,"y":0,"width":10,"height":10,"canvasSide":\#(json)}"#
            return try JSONDecoder().decode(WidgetDrawingBounds.self, from: Data(bounds.utf8)).canvasSide
        }
        #expect(try side("1e12") == 4_096)
        #expect(try side("-3") == 1)
        #expect(try side("390") == 390)
    }

    @Test func syncSkipsRevisionItAlreadyPublished() async {
        let env = SyncEnvironment()
        env.gateway.state = Self.state(authorUserID: UUID(), canvasSide: 280)
        env.gateway.signedURL = URL(string: "https://example.com/payload")

        await env.service.sync(identity: Self.identity())
        await env.service.sync(identity: Self.identity())

        #expect(env.localStore.savedCalls.count == 1)
    }

    /// A nickname (or a rename) must reach the label on the widget without waiting for a new drawing.
    @Test func syncPublishesAPartnerDrawingAgainWhenTheNameForThePartnerChanges() async {
        let env = SyncEnvironment()
        let partnerID = UUID()
        let myID = UUID()
        env.gateway.state = Self.state(authorUserID: partnerID, canvasSide: 280)
        env.gateway.signedURL = URL(string: "https://example.com/payload")
        func identity(partnerName: String) -> WidgetSyncIdentity {
            WidgetSyncIdentity(currentUserID: myID, currentDisplayName: "Me", partnerDisplayName: partnerName)
        }

        await env.service.sync(identity: identity(partnerName: "Partner"))
        await env.service.sync(identity: identity(partnerName: "Babe"))
        await env.service.sync(identity: identity(partnerName: "Babe"))

        #expect(env.localStore.savedCalls.map(\.authorName) == ["Partner", "Babe"])
    }

    @Test func syncMarksOwnRevisionSeenWhileTheWidgetShowsIt() async throws {
        let env = SyncEnvironment()
        let identity = Self.identity()
        env.gateway.state = Self.state(authorUserID: try #require(identity.currentUserID), canvasSide: 280)
        env.gateway.signedURL = URL(string: "https://example.com/payload")

        await env.service.sync(identity: identity)

        #expect(env.localStore.savedCalls.isEmpty)
    }

    /// A lapsed subscription hides the widget files but keeps the drawing. When
    /// access came back, the person's own last drawing never reappeared.
    @Test func syncPublishesOwnRevisionAgainAfterAPrivacyHide() async throws {
        let env = SyncEnvironment()
        let identity = Self.identity()
        env.gateway.state = Self.state(authorUserID: try #require(identity.currentUserID), canvasSide: 280)
        env.gateway.signedURL = URL(string: "https://example.com/payload")
        env.localStore.isShowingDrawing = false

        await env.service.sync(identity: identity)

        let save = try #require(env.localStore.savedCalls.first)
        #expect(save.data == env.downloadedData)
        #expect(save.authorName == "Me")
    }

    /// An older build marked the hidden drawing as seen, so the widget stayed
    /// empty even though nothing new arrived.
    @Test func syncPublishesASeenRevisionAgainWhileTheWidgetIsEmpty() async {
        let env = SyncEnvironment()
        env.gateway.state = Self.state(authorUserID: UUID(), canvasSide: 280)
        env.gateway.signedURL = URL(string: "https://example.com/payload")
        await env.service.sync(identity: Self.identity())

        env.localStore.isShowingDrawing = false
        await env.service.sync(identity: Self.identity())

        #expect(env.localStore.savedCalls.count == 2)
    }

    @Test func syncCoalescesDuplicateInFlightRequests() async throws {
        let downloadedData = SyncEnvironment.makeDrawing().dataRepresentation()
        let downloader = SyncSuspendingDownloaderSpy(data: downloadedData)
        let env = SyncEnvironment(downloadedData: downloadedData, downloader: downloader)
        let partnerID = UUID()
        let identity = Self.identity()
        env.gateway.state = Self.state(authorUserID: partnerID, canvasSide: 280)
        env.gateway.signedURL = URL(string: "https://example.com/payload")

        async let firstSync: Void = env.service.sync(identity: identity)
        await downloader.waitUntilDownloadStarted()
        async let duplicateSync: Void = env.service.sync(identity: identity)
        await Task.yield()

        await downloader.resume()
        await firstSync
        await duplicateSync

        // The duplicate collapses onto the in-flight run, then triggers a single trailing
        // re-check so a revision committed after the first pass read the canvas state is
        // still seen. So the gateway state is read twice (once per pass), but the
        // expensive download + save runs only once: the trailing pass finds the revision
        // already applied and stops before downloading it again.
        #expect(env.gateway.getCanvasStateCallCount == 2)
        #expect(await downloader.downloadCount == 1)
        #expect(env.localStore.savedCalls.count == 1)
    }

    /// A partner's drawing that finished downloading after the person saved
    /// their own drawing used to overwrite it on the widget and canvas.
    @Test func partnerDrawingDownloadedWhileTheUserSavedIsNotApplied() async throws {
        let downloadedData = SyncEnvironment.makeDrawing().dataRepresentation()
        let downloader = SyncSuspendingDownloaderSpy(data: downloadedData)
        let env = SyncEnvironment(downloadedData: downloadedData, downloader: downloader)
        let partnerID = UUID()
        env.gateway.state = Self.state(authorUserID: partnerID, canvasSide: 280)
        env.gateway.signedURL = URL(string: "https://example.com/payload")

        async let sync: Void = env.service.sync(identity: Self.identity())
        await downloader.waitUntilDownloadStarted()
        // The person sends a drawing while the partner's one downloads.
        env.pendingStore.markPending(
            Self.uploadPayload(for: Data([0x09])),
            contentHash: WidgetCanvasUploadService.sha256Hex(of: Data([0x09]))
        )
        await downloader.resume()
        await sync

        #expect(env.localStore.savedCalls.isEmpty)
    }

    @Test func syncSkipsWhileLocalUploadIsPending() async {
        let env = SyncEnvironment()
        env.gateway.state = Self.state(authorUserID: UUID(), canvasSide: 280)
        env.gateway.signedURL = URL(string: "https://example.com/payload")
        env.pendingStore.markPending(
            Self.uploadPayload(for: env.downloadedData),
            contentHash: WidgetCanvasUploadService.sha256Hex(of: env.downloadedData)
        )

        await env.service.sync(identity: Self.identity())

        #expect(env.localStore.savedCalls.isEmpty)
        #expect(env.uploadSpy.uploadedPayloads.isEmpty)
    }

    @Test func syncRetriesStalePendingUploadBeforePullingRemoteRevision() async {
        let env = SyncEnvironment()
        let contentHash = WidgetCanvasUploadService.sha256Hex(of: env.downloadedData)
        env.localStore.savedDrawingData = env.downloadedData
        env.gateway.state = Self.state(authorUserID: UUID(), canvasSide: 280)
        env.gateway.signedURL = URL(string: "https://example.com/payload")
        env.pendingStore.markPending(
            Self.uploadPayload(for: env.downloadedData),
            contentHash: contentHash,
            at: Date(timeIntervalSince1970: 0)
        )

        await env.service.sync(identity: Self.identity())

        #expect(env.uploadSpy.uploadedPayloads.count == 1)
        #expect(!env.pendingStore.hasPending)
        #expect(env.localStore.savedCalls.count == 1)
    }

    @Test func syncKeepsPendingUploadWhenRetryFails() async {
        let env = SyncEnvironment()
        let contentHash = WidgetCanvasUploadService.sha256Hex(of: env.downloadedData)
        env.localStore.savedDrawingData = env.downloadedData
        env.uploadSpy.error = WidgetCanvasGatewayError.emptyResponse
        env.gateway.state = Self.state(authorUserID: UUID(), canvasSide: 280)
        env.gateway.signedURL = URL(string: "https://example.com/payload")
        env.pendingStore.markPending(
            Self.uploadPayload(for: env.downloadedData),
            contentHash: contentHash,
            at: Date(timeIntervalSince1970: 0)
        )

        await env.service.sync(identity: Self.identity())

        #expect(env.uploadSpy.uploadedPayloads.count == 1)
        #expect(env.pendingStore.hasPending)
        #expect(env.localStore.savedCalls.isEmpty)
    }

    @Test func temporaryPrivacyHidePreservesPendingDrawingUntilPermanentPurge() async {
        let env = SyncEnvironment()
        env.pendingStore.markPending(
            Self.uploadPayload(for: env.downloadedData),
            contentHash: WidgetCanvasUploadService.sha256Hex(of: env.downloadedData)
        )

        await env.service.hideForPrivacy()

        #expect(env.pendingStore.hasPending)

        await env.service.clearForPrivacy()

        #expect(!env.pendingStore.hasPending)
    }

    @Test func privacyClearPreventsWaitingDifferentIdentityFromRestartingSync() async {
        let downloadedData = SyncEnvironment.makeDrawing().dataRepresentation()
        let downloader = SyncSuspendingDownloaderSpy(data: downloadedData)
        let env = SyncEnvironment(downloadedData: downloadedData, downloader: downloader)
        let partnerID = UUID()
        env.gateway.state = Self.state(authorUserID: partnerID, canvasSide: 280)
        env.gateway.signedURL = URL(string: "https://example.com/payload")

        let firstSync = Task {
            await env.service.sync(identity: Self.identity())
        }
        await downloader.waitUntilDownloadStarted()

        let waitingSync = Task {
            await env.service.sync(
                identity: WidgetSyncIdentity(
                    currentUserID: UUID(),
                    currentDisplayName: "Different user",
                    partnerDisplayName: "Different partner"
                )
            )
        }
        let privacyClear = Task { await env.service.clearForPrivacy() }
        await downloader.waitUntilDownloadCancelled()
        await downloader.resume()

        await firstSync.value
        await waitingSync.value
        await privacyClear.value

        #expect(env.gateway.getCanvasStateCallCount == 1)
        #expect(await downloader.downloadCount == 1)
        #expect(env.localStore.savedCalls.isEmpty)
    }

    static let revisionCreatedAt = Date(timeIntervalSince1970: 1_700_000_000)

    private static func state(authorUserID: UUID, canvasSide: Double) -> WidgetCanvasState {
        WidgetCanvasState(
            canvasID: UUID(),
            activeRevisionID: UUID(),
            activeRevisionAuthorUserID: authorUserID,
            payloadMediaAssetID: UUID(),
            bounds: WidgetDrawingBounds(x: 0, y: 0, width: 100, height: 100, canvasSide: canvasSide),
            revisionCreatedAt: revisionCreatedAt
        )
    }

    private static func identity() -> WidgetSyncIdentity {
        WidgetSyncIdentity(currentUserID: UUID(), currentDisplayName: "Me", partnerDisplayName: "Partner")
    }

    private static func uploadPayload(for data: Data) -> WidgetDrawingUploadPayload {
        WidgetDrawingUploadPayload(
            drawingData: data,
            canvasSide: 320,
            strokeCount: 1,
            pointCount: 1,
            bounds: CGRect(x: 0, y: 0, width: 100, height: 100)
        )
    }
}

@MainActor
private final class SyncEnvironment {
    let gateway = SyncGatewaySpy()
    let localStore = SyncLocalStoreSpy()
    let uploadSpy: SyncUploadSpy
    let pendingStore: WidgetPendingUploadStore
    let downloadedData: Data
    let defaults = UserDefaults(suiteName: UUID().uuidString) ?? .standard
    let service: WidgetCanvasSyncService

    init(
        downloadedData: Data? = nil,
        downloader: (any WidgetPayloadDownloading)? = nil
    ) {
        let drawingData = downloadedData ?? Self.makeDrawing().dataRepresentation()
        self.downloadedData = drawingData
        let pendingDefaults = UserDefaults(suiteName: UUID().uuidString) ?? .standard
        pendingStore = WidgetPendingUploadStore(defaults: pendingDefaults)
        uploadSpy = SyncUploadSpy(pendingStore: pendingStore)
        service = WidgetCanvasSyncService(
            gateway: gateway,
            localStore: localStore,
            downloader: downloader ?? SyncDownloaderSpy(data: drawingData),
            pendingStore: pendingStore,
            pendingUploader: uploadSpy,
            defaults: defaults
        )
    }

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

private nonisolated final class SyncDownloaderSpy: WidgetPayloadDownloading, @unchecked Sendable {
    let data: Data
    private(set) var downloadCount = 0
    init(data: Data) { self.data = data }
    func download(from url: URL) -> Data {
        downloadCount += 1
        return data
    }
}

private actor SyncSuspendingDownloaderSpy: WidgetPayloadDownloading {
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

private nonisolated final class SyncLocalStoreSpy: WidgetCanvasManaging, @unchecked Sendable {
    func capturePublicationTicket(for payload: WidgetDrawingUploadPayload) -> WidgetCanvasPublicationTicket {
        widgetPublicationTestTicket(for: payload)
    }
    func acceptPublication(_: WidgetCanvasPublicationTicket, revisionID _: UUID) {}

    struct SaveCall {
        let data: Data
        let canvasSize: CGSize
        let authorName: String?
        let createdAt: Date
        let accessibilityText: String?
    }
    private(set) var savedCalls: [SaveCall] = []
    var savedDrawingData: Data?
    var isShowingDrawing = true

    func loadSavedDrawing() -> Data? { savedDrawingData }
    func loadSavedSnapshot() -> WidgetCanvasSnapshot? {
        savedCalls.last.map {
            WidgetCanvasSnapshot(
                drawingData: $0.data, authorName: $0.authorName, createdAt: $0.createdAt,
                accessibilityText: $0.accessibilityText
            )
        }
    }
    func isShowingSavedDrawing() -> Bool { isShowingDrawing }
    func saveDescribedDrawing(
        _ drawingData: Data, canvasSize: CGSize, authorName: String?, createdAt: Date,
        revisionID _: UUID?, accessibilityText: String?, publicationID _: UUID?
    ) {
        savedCalls.append(
            SaveCall(
                data: drawingData, canvasSize: canvasSize, authorName: authorName,
                createdAt: createdAt, accessibilityText: accessibilityText
            )
        )
    }
    func clearForPrivacy() {}
}

private nonisolated final class SyncUploadSpy: WidgetCanvasUploading, @unchecked Sendable {
    private let pendingStore: WidgetPendingUploadStore
    private(set) var uploadedPayloads: [WidgetDrawingUploadPayload] = []
    var error: Error?

    init(pendingStore: WidgetPendingUploadStore) {
        self.pendingStore = pendingStore
    }

    func send(_: WidgetDrawingUploadPayload) -> WidgetDrawingDelivery { .delivered }

    // swiftlint:disable:next async_without_await
    func uploadPending(_ payload: WidgetDrawingUploadPayload) async throws {
        uploadedPayloads.append(payload)
        if let error {
            throw error
        }
        pendingStore.clearPending(payload.publicationID)
    }
}

private nonisolated final class SyncGatewaySpy: WidgetCanvasGateway, @unchecked Sendable {
    var state: WidgetCanvasState?
    var signedURL: URL?
    var stateError: (any Error)?
    private(set) var getCanvasStateCallCount = 0

    func getCanvasState() throws -> WidgetCanvasState? {
        getCanvasStateCallCount += 1
        if let stateError { throw stateError }
        return state
    }
    func signedPayloadURL(mediaAssetID: UUID) -> URL? { signedURL }
    func listRevisions(
        canvasID: UUID,
        limit: Int,
        createdBefore: Date?,
        createdBeforeRevisionID: UUID?
    ) -> [WidgetDrawingRevisionSummary] { [] }

    func getOrCreateCanvas() throws -> WidgetCanvasReference { throw WidgetCanvasGatewayError.emptyResponse }
    func reserveDrawingUpload(
        coupleID: UUID,
        canvasID: UUID,
        revisionID: UUID,
        operation: WidgetCanvasClientOperation
    ) throws -> MediaUploadReservation { throw WidgetCanvasGatewayError.emptyResponse }
    func uploadPayload(reservation: MediaUploadReservation, data: Data) throws -> String {
        throw WidgetCanvasGatewayError.emptyResponse
    }
    func finalizeDrawingUpload(
        _ input: WidgetDrawingFinalizeInput,
        operation: WidgetCanvasClientOperation
    ) throws { throw WidgetCanvasGatewayError.emptyResponse }
    func submitRevision(
        _ submission: WidgetDrawingRevisionSubmission,
        operation: WidgetCanvasClientOperation
    ) throws -> WidgetDrawingRevisionResult { throw WidgetCanvasGatewayError.emptyResponse }
}
